-- Offline test of WritCrafter in awkward situations, of WritCrafterTests and of its rules: plays a while in the made-up
-- game with WritCrafter's real code, and lets the rules judge what was written down.
--   luajit tests/test_tests.lua        (from the repo root; needs addontestlog beside this project)

package.path = "tests/?.lua;" .. package.path
local Game = require("fakegame")
local TOOL = "../addontestlog/"

local failures = 0
local function Check(what, got, want)
    if want == nil then want = true end
    if got ~= want then failures = failures + 1 end
    print(got == want and "ok    " .. what or string.format("FAIL  %s (got %s, expected %s)", what, tostring(got), tostring(want)))
end

-- Judging, as report.lua does it ----------------------------------------------------------------------------------

local rules = dofile("tests/rules.lua")
local byId = {}
for _, rule in ipairs(rules.tests) do byId[rule.id] = rule end

local Session = {}
Session.__index = Session
function Session:All(kind, IsWanted)
    local found = {}
    for _, entry in ipairs(self.entries) do
        if entry.k == kind then
            local data = entry.d or {}
            data.times, data.at = entry.n or 1, entry.t
            if not IsWanted or IsWanted(data) then found[#found + 1] = data end
        end
    end
    return found
end
function Session:First(kind, IsWanted) return self:All(kind, IsWanted)[1] end
local function Judge(id, entries)
    local verdict, text = byId[id].Check(setmetatable({ entries = entries }, Session))
    return verdict, text
end

-- Things ---------------------------------------------------------------------------------------------------------------

local BREAD, MEAD, STEW, FLOUR, HONEY, MEAT = 1, 2, 3, 11, 12, 13
local BOX, EVENT_BOX, WAX, ODD_SWORD, WRIT, FILLER = 21, 22, 23, 24, 31, 41
Game.items = {
    [BREAD] = { name = "Bread", type = ITEMTYPE_FOOD }, [MEAD] = { name = "Mead", type = ITEMTYPE_DRINK },
    [STEW] = { name = "Stew", type = ITEMTYPE_FOOD, quality = 4 },
    [FLOUR] = { name = "Flour", type = ITEMTYPE_INGREDIENT }, [HONEY] = { name = "Honey", type = ITEMTYPE_INGREDIENT },
    [MEAT] = { name = "Meat", type = ITEMTYPE_INGREDIENT },
    [WAX] = { name = "Survey", type = ITEMTYPE_TROPHY, special = SPECIALIZED_ITEMTYPE_TROPHY_SURVEY_REPORT },
    [ODD_SWORD] = { name = "Intricate Sword", type = ITEMTYPE_WEAPON, trait = ITEM_TRAIT_TYPE_WEAPON_INTRICATE, craft = CRAFTING_TYPE_PROVISIONING },
    [BOX] = { name = "Provisioner's Pack", type = ITEMTYPE_CONTAINER, contents = { WAX, ODD_SWORD } },
    [EVENT_BOX] = { name = "Event Box", type = ITEMTYPE_CONTAINER, contents = { WAX } },
    [FILLER] = { name = "Junk", type = ITEMTYPE_TRASH },
}
Game.items[WRIT] = { name = "Sealed Provisioning Writ", type = ITEMTYPE_MASTER_WRIT, icon = "/esoui/art/icons/master_writ_provisioning.dds",
    text = "Craft 8 Stew",
    gives = { name = "A Masterful Feast", type = QUEST_TYPE_CRAFTING, master = STEW, tasks = { { text = "Craft Stew", itemId = STEW, max = 8 } },
        gold = 362, vouchers = 6 } }

local function DailyWrit(boxes)
    return { name = "Provisioner Writ", type = QUEST_TYPE_CRAFTING, gold = 100, boxes = boxes or { BOX },
        tasks = { { text = "Craft Bread", itemId = BREAD, max = 1 }, { text = "Craft Mead", itemId = MEAD, max = 1 } } }
end

local saved
local function Login(settings)
    Game.recipes = {
        { result = BREAD, count = 4, ingredients = { FLOUR }, isKnown = true }, { result = MEAD, count = 4, ingredients = { HONEY }, isKnown = true },
        { result = STEW, count = 4, ingredients = { MEAT }, isKnown = true },
    }
    for _, bag in pairs(Game.bags) do for index in pairs(bag) do bag[index] = nil end end
    for index in pairs(Game.quests) do Game.quests[index] = nil end
    Game.isPlus, Game.rank, Game.isDeconstructStuck, Game.interaction = true, 50, false, INTERACTION_NONE
    WritCrafterVars, AddonTestLogVars, AddonTestLog = nil, nil, nil
    Game.currency = { [CURT_MONEY] = 5000, [CURT_WRIT_VOUCHERS] = 40 }
    Game.Put(BAG_BANK, FILLER, 7)
    local WC = Game.Login(settings)
    Game.NewControl("WritCrafterQueueWindow", nil, { 100, 100, 900, 700 }):SetHidden(true)
    Game.NewControl("WritCrafterExclusionsWindow", nil, { 100, 100, 900, 700 }):SetHidden(true)
    ZO_PlayerInventoryList = Game.NewControl(nil)
    ZO_PlayerInventoryList:SetHidden(true)
    dofile(TOOL .. "AddonTestLog/AddonTestLog.lua")
    dofile("tests/WritCrafterTests/WritCrafterTests.lua")
    Game.Fire(EVENT_ADD_ON_LOADED, "AddonTestLog")
    Game.Fire(EVENT_ADD_ON_LOADED, "WritCrafterTests")
    Game.Fire(EVENT_PLAYER_ACTIVATED)
    Game.Wait(8)
    saved = AddonTestLogVars["NA Megaserver"]["@me"]["$AccountWide"].sessions
    return WC
end
local function Entries() return saved[#saved].entries end
local function Passes(id, want)
    local verdict, text = Judge(id, Entries())
    if want == nil then want = true end
    if want == "not seen" then want = nil end
    Check(string.format("%-5s %s%s", id, byId[id].what, want and "" or want == nil and " (not seen)" or " (a mistake is noticed)"),
        tostring(verdict) .. (verdict ~= want and " " .. tostring(text) or ""), tostring(want))
end
local function NoMistakes(what)
    local mistakes = {}
    for _, entry in ipairs(Entries()) do
        if entry.k == "probe error" then mistakes[#mistakes + 1] = entry.d.what .. ": " .. entry.d.text end
    end
    Check(what .. ": the recorder makes no mistakes", table.concat(mistakes, " | "), "")
end
local function Said(text)
    for _, line in ipairs(Game.chat) do if line:find(text, 1, true) then return true end end
    return false
end

local BOARD = { name = "Provisioning Writs", isObject = true }
local CRATE = { name = "Provisioner Delivery Crate", isObject = true }
local ROLIS = { name = "Rolis Hlaalu" }

-- A day of daily writs, with everything that can go a little wrong ------------------------------------------------------

print("A daily run")
local WC = Login()
Passes("ST0")
Game.Put(BAG_VIRTUAL, FLOUR, 50)
BOARD.offers = { DailyWrit({ BOX, EVENT_BOX }) }
Game.Talk(BOARD)
Game.Wait(4)
Game.Leave()
Check("the board's writ is in the journal", GetJournalQuestName(1), "Provisioner Writ")
Game.OpenStation(CRAFTING_TYPE_PROVISIONING)
Game.Wait(8)
Check("honey is missing: says so and stays at the station", Said("Can't craft for a writ") and GetCraftingInteractionType(), CRAFTING_TYPE_PROVISIONING)
Game.CloseStation()
Game.Wait(2)
Passes("OC4", "not seen")
Game.Put(BAG_VIRTUAL, HONEY, 50)
Game.OpenStation(CRAFTING_TYPE_PROVISIONING)
Game.Wait(8)
Check("with honey: done, and it left the station", GetCraftingInteractionType(), 0)
Check("  nothing made twice: 4 of each", GetItemLinkStacks(Game.Link(BREAD)) + GetItemLinkStacks(Game.Link(MEAD)), 8)
Check("  the status strip shows it ready to deliver", WC.WritStatus.StatusOf(CRAFTING_TYPE_PROVISIONING), "ready")
local function DeliveryListed()
    for _, condition in ipairs(WC.Daily.Conditions()) do if condition.text == "Deliver Goods" then return true end end
    return false
end
Check("  its delivery task isn't daily work: no station searches it", DeliveryListed(), false)
Check("  the quest is known as provisioning's, so other crafts don't search it", WC.Dialogs.LearnedCraft("Provisioner Writ"),
    CRAFTING_TYPE_PROVISIONING)
-- What a craft makes: the writ's own items are badged for its quest, and what it makes beyond them (3 of 4) is an extra.
local function CraftedFor(itemId)
    local quest, extras = nil, 0
    for slotIndex in WC.Inventory.Slots(BAG_BACKPACK) do
        if GetItemId(BAG_BACKPACK, slotIndex) == itemId then
            quest = quest or WC.DailyItems.QuestFor(BAG_BACKPACK, slotIndex)
            local todo = WC.character.rewardTodo and WC.character.rewardTodo[WC.Util.UniqueId(BAG_BACKPACK, slotIndex)]
            extras = extras + (todo and todo.extra and todo.quantity or 0)
        end
    end
    return tostring(quest) .. ", " .. extras .. " extra"
end
Check("  bread and mead: badged for the writ, 3 of each extra", CraftedFor(BREAD) .. " | " .. CraftedFor(MEAD),
    "Provisioner Writ, 3 extra | Provisioner Writ, 3 extra")
Passes("OC4") Passes("DR8") Passes("DR9") Passes("DR1")

-- The backpack is full at the crate.
for i = 1, GetNumBagFreeSlots(BAG_BACKPACK) do Game.Put(BAG_BACKPACK, FILLER, 200) end
Game.Talk(CRATE)
Game.Wait(4)
Check("full backpack: not handed in", GetJournalQuestName(1), "Provisioner Writ")
Check("  and it says why", Said("your backpack is full"))
Game.Leave()
Game.Wait(4)
for index = 10, 30 do Game.Take(BAG_BACKPACK, index, 200) end
Game.Talk(CRATE)
Game.Wait(4)
Check("with room: handed in", GetJournalQuestName(1), "")
Game.Leave()
Game.Wait(20)
Passes("RW20") Passes("DR10") Passes("DR11") Passes("EV1") Passes("WG1")

-- What the box gave: a survey for the bank, a sword to take apart; and the game doesn't answer.
Check("the box's things are remembered", next(WC.character.rewardTodo) ~= nil)
Game.isDeconstructStuck = true
Game.OpenStation(CRAFTING_TYPE_PROVISIONING)
Game.Wait(14)
Check("deconstruction gets no answer: says so, with the banner, and stops (DC7)",
    Said("made no progress") and not WritCrafterBanner:IsHidden() and not WC.Engine.IsRunning())
Game.CloseStation()
Game.Wait(2)
Passes("DC1")
Game.OpenBank()
Game.Wait(8)
Game.CloseBank()
Game.Wait(2)
Check("the gold is in the bank", GetCurrentMoney(), 5000)
Passes("WG8") Passes("BK1")
Game.isDeconstructStuck = false
Game.OpenStation(CRAFTING_TYPE_PROVISIONING)
Game.Wait(14)
Game.CloseStation()
Game.Wait(2)
Check("next time the sword is taken apart", (GetItemLinkStacks(Game.Link(ODD_SWORD))), 0)
Game.OpenStore()
Game.Wait(6)
Game.CloseStore()
Game.Wait(2)
Passes("BK3")
NoMistakes("a daily run")

-- Pay ------------------------------------------------------------------------------------------------------------------

print("\nGold and vouchers")
WC = Login()
local ordinary = Game.AddQuest({ name = "The Lost Sheep", type = 1, tasks = {}, gold = 500 })
Game.FinishQuest(ordinary)
Game.Wait(6)
Check("an ordinary quest's gold isn't counted (WG6)", WC.character.rewardGold or 0, 0)
Passes("WG6")
Game.Put(BAG_VIRTUAL, MEAT, 50)
WC.settings.rewardActions.vouchers = "leave"
local function HandInMaster()
    Game.Put(BAG_BACKPACK, WRIT, 1, STEW)
    WC.Queue.Add(WC.Util.UniqueId(BAG_BACKPACK, ZO_GetNextBagSlotIndex(BAG_BACKPACK)), Game.Link(WRIT, STEW))
    Game.OpenStation(CRAFTING_TYPE_PROVISIONING)
    Game.Wait(8)
    Game.CloseStation()
    WC.Rolis.AcceptCrafted(true)
    Game.Wait(4)
    Game.Talk(ROLIS)
    Game.Wait(4)
    Game.Leave()
    Game.Wait(8)
end
HandInMaster()
Check("master writ handed in at Rolis", GetCurrencyAmount(CURT_WRIT_VOUCHERS), 46)
Check("Keep on Character: its vouchers aren't counted (WV2)", WC.character.rewardVouchers or 0, 0)
Passes("WV2") Passes("WG1") Passes("MW1")
Game.Wait(20)
Passes("MW2")
WC.settings.rewardActions.vouchers = nil
HandInMaster()
Check("Deposit: they are", WC.character.rewardVouchers, 6)
Game.OpenBank(BAG_HOUSE_BANK_ONE)
Game.Wait(4)
Game.CloseBank()
Game.Wait(2)
Check("a house chest takes nothing (WV3)", WC.character.rewardVouchers, 6)
Passes("WV3")
Game.OpenBank()
Game.Wait(4)
Game.CloseBank()
Game.Wait(2)
Check("the bank takes just those", GetCurrencyAmount(CURT_WRIT_VOUCHERS), 46)
Passes("WG8")
NoMistakes("gold and vouchers")

-- Rolis, more than one batch, and a stack of the same writ -----------------------------------------------------------------

print("\nRolis")
WC = Login()
Game.Put(BAG_BACKPACK, STEW, 40)
local stack = Game.Put(BAG_BACKPACK, WRIT, 1, STEW)
Game.bags[BAG_BACKPACK][stack].count = 3
Game.Fire(EVENT_INVENTORY_SINGLE_SLOT_UPDATE, BAG_BACKPACK, stack, false, 0, 0, 2)
WC.Rolis.AcceptCrafted(true)
Game.Wait(4)
Check("one of three writs accepted", GetSlotStackSize(BAG_BACKPACK, stack), 2)
Game.Talk(ROLIS)
Game.Wait(6)
Check("handed in, conversation over, next one accepted", GetSlotStackSize(BAG_BACKPACK, stack) .. " " .. GetJournalQuestName(1), "1 A Masterful Feast")
Game.Wait(28)
Passes("MW2") Passes("MW3") Passes("AX5")

NoMistakes("Rolis")

-- An accepted master writ waiting for delivery isn't a daily writ: its delivery task is no daily task.
local function DailyTexts()
    local texts = {}
    for _, condition in ipairs(WC.Daily.Conditions()) do texts[#texts + 1] = condition.text end
    table.sort(texts)
    return table.concat(texts, "|")
end
Check("the accepted master writ's delivery isn't a daily task", DailyTexts(), "")
Game.AddQuest(DailyWrit())
Game.Wait(1)
Check("beside it, the daily writ's tasks are", DailyTexts(), "Craft Bread: 0 / 1|Craft Mead: 0 / 1")
Check("the master writ is known as accepted", WC.Master.Accepted()[1] and WC.Master.Accepted()[1].quest, "A Masterful Feast")

-- In the game a Rolis talk can show a page naming someone else; it's still the same talk, and its end is
-- what ties the next writs accepted to the round.
print("  a page naming someone else during a Rolis talk")
WC = Login()
Game.Put(BAG_BACKPACK, STEW, 40)
stack = Game.Put(BAG_BACKPACK, WRIT, 1, STEW)
Game.bags[BAG_BACKPACK][stack].count = 2
Game.Fire(EVENT_INVENTORY_SINGLE_SLOT_UPDATE, BAG_BACKPACK, stack, false, 0, 0, 2)
WC.Rolis.AcceptCrafted(true)
Game.Wait(4)
Game.Talk(ROLIS)
Game.OtherPage("")
Game.Wait(6)
Check("handed in, next one accepted", GetSlotStackSize(BAG_BACKPACK, stack), 0)
Game.Wait(28)
Passes("MW3")
NoMistakes("Rolis, page naming someone else")

-- Two sealed writs asking for the same thing (in the game they don't stack: their links differ in other fields).
print("  two identical writs, both queued")
WC = Login()
Game.Put(BAG_VIRTUAL, MEAT, 50)
local twins = {}
for i = 1, 2 do
    local slot = Game.Put(BAG_BACKPACK, WRIT, 1, STEW)
    twins[i] = WC.Util.UniqueId(BAG_BACKPACK, slot)
    WC.Queue.Add(twins[i], Game.Link(WRIT, STEW))
end
Game.OpenStation(CRAFTING_TYPE_PROVISIONING)
Game.Wait(12)
Check("enough stew for both", GetItemLinkStacks(Game.Link(STEW)) >= 16, true)
Check("  both are crafted", tostring(WC.Reservations.GetWritStatus(twins[1]).crafted) .. " " .. tostring(WC.Reservations.GetWritStatus(twins[2]).crafted), "true true")
Game.CloseStation()
Game.Wait(2)

-- The older writ in the bank, the newer one in the backpack: items go to the backpack's first, whatever order the station
-- works in. Each craft still counts, and nothing is reported as a problem.
print("  two identical writs, the older one in the bank")
WC = Login()
Game.chat = {}
Game.Put(BAG_VIRTUAL, MEAT, 50)
local older = WC.Util.UniqueId(BAG_BANK, Game.Put(BAG_BANK, WRIT, 1, STEW))
local newer = WC.Util.UniqueId(BAG_BACKPACK, Game.Put(BAG_BACKPACK, WRIT, 1, STEW))
WC.Queue.Add(older, Game.Link(WRIT, STEW))
WC.Queue.Add(newer, Game.Link(WRIT, STEW))
Game.OpenStation(CRAFTING_TYPE_PROVISIONING)
Game.Wait(12)
Check("  both are crafted, 8 stew each", tostring(WC.Reservations.GetWritStatus(older).crafted) .. " "
    .. tostring(WC.Reservations.GetWritStatus(newer).crafted) .. " " .. GetItemLinkStacks(Game.Link(STEW)), "true true 16")
Check("  no problem reported, and both counted as done", tostring(Said("made no progress")) .. " " .. tostring(Said("Done: 2")),
    "false true")
Game.CloseStation()
Game.Wait(2)

-- The game predicts no glyph while one of its runes isn't translated yet; the first craft translates it.
print("  enchanting with a rune not translated yet")
WC = Login()
local JEHADE, DENIMA, KUTA, FEAT_GLYPH, ENCHANTING_WRIT = 64508, 45836, 45854, 45871, 51
Game.items[JEHADE] = { name = "Jehade", type = ITEMTYPE_ENCHANTING_RUNE_POTENCY }
Game.items[DENIMA] = { name = "Denima", type = ITEMTYPE_ENCHANTING_RUNE_ESSENCE }
Game.items[KUTA] = { name = "Kuta", type = ITEMTYPE_ENCHANTING_RUNE_ASPECT }
Game.items[FEAT_GLYPH] = { name = "Superb Glyph of Reduce Feat Cost", type = ITEMTYPE_GLYPH_JEWELRY, quality = 5 }
Game.items[ENCHANTING_WRIT] = { name = "Sealed Enchanter Writ", type = ITEMTYPE_MASTER_WRIT,
    icon = "/esoui/art/icons/master_writ_enchanting.dds", text = "Craft 1 Superb Glyph of Reduce Feat Cost" }
Game.glyphs[JEHADE .. ":" .. DENIMA .. ":" .. KUTA] = FEAT_GLYPH
Game.knownRunes = { [JEHADE] = true, [KUTA] = true }
for _, rune in ipairs({ JEHADE, DENIMA, KUTA }) do Game.Put(BAG_VIRTUAL, rune, 5) end
local writSlot = Game.Put(BAG_BACKPACK, ENCHANTING_WRIT, 1, 1)
Game.bags[BAG_BACKPACK][writSlot].link = "|H1:item:" .. ENCHANTING_WRIT .. ":0:0:0:0:0:" .. FEAT_GLYPH .. ":207:5:0:0:0:0:0:0:0:0:0:0:0:0:0:0|h|h"
Game.Fire(EVENT_INVENTORY_SINGLE_SLOT_UPDATE, BAG_BACKPACK, writSlot, false, 0, 0, 1)
local glyphWrit = WC.Util.UniqueId(BAG_BACKPACK, writSlot)
WC.Queue.Add(glyphWrit, GetItemLink(BAG_BACKPACK, writSlot), true)   -- Kuta is on the shipped list: queued anyway
Game.OpenStation(CRAFTING_TYPE_ENCHANTING)
Game.Wait(8)
Check("the glyph is made, and Denima is now known", GetItemLinkStacks(Game.Link(FEAT_GLYPH)) .. " " .. tostring(IsRuneKnown(DENIMA)), "1 true")
Check("  the writ counts as crafted", tostring(WC.Reservations.GetWritStatus(glyphWrit).crafted), "true")
Check("  no complaint", Said("doesn't match the writ"), false)
Game.CloseStation()
Game.Wait(2)

-- Reward boxes and writ accepting both use items, one at a time (WC.ItemUse), and neither works during a conversation.
print("  boxes, writs and conversations at the same time")
WC = Login()
Game.Put(BAG_BACKPACK, STEW, 8)
Game.Put(BAG_BACKPACK, WRIT, 1, STEW)
Game.FinishQuest(Game.AddQuest(DailyWrit({ BOX, BOX })))
WC.Rolis.AcceptCrafted(true)
Game.Wait(20)
Check("two reward boxes opened and a writ accepted, all at once", (GetItemLinkStacks(Game.Link(BOX))) .. " " .. GetJournalQuestName(1),
    "0 A Masterful Feast")
Game.FinishQuest(1)
Game.Put(BAG_BACKPACK, STEW, 8)
Game.Put(BAG_BACKPACK, WRIT, 1, STEW)
Game.Talk(CRATE)
WC.Rolis.AcceptCrafted(true)
Game.Wait(6)
Check("while talking to someone, accepting waits", GetNumJournalQuests(), 0)
Game.Leave()
Game.Wait(6)
Check("  and carries on once the conversation ends", GetJournalQuestName(1), "A Masterful Feast")
NoMistakes("boxes, writs and conversations")

-- Levelling skills with writs ----------------------------------------------------------------------------------------------------

print("\nSkills from daily writs")
-- What the banner says after handing in a daily writ that brings these skills up, "" without one.
local function AfterDaily(rankUps, changes)
    if rawget(_G, "WritCrafterBanner") then WritCrafterBanner:SetHidden(true) end
    local quest = DailyWrit({})
    quest.rankUps = rankUps
    for name, value in pairs(changes or {}) do quest[name] = value end
    Game.FinishQuest(Game.AddQuest(quest))
    Game.Wait(2)
    local banner = rawget(_G, "WritCrafterBanner")
    local text = banner and not banner:IsHidden() and banner.title:GetText() .. "|" .. banner.detail:GetText() or ""
    Game.Wait(8)
    return text
end
local MORPH = "Skill1 can be morphed now. Morph it or slot another skill before the next writ."
WC = Login()
Check("rank 3: nothing", AfterDaily({ { 1, 3, 0 } }), "")
Check("rank 4 of a base skill", AfterDaily({ { 1, 4, 0 } }), "Skill Ready to Morph|" .. MORPH)
Check("  also in chat", Said(MORPH))
Check("rank 4 of a morph", AfterDaily({ { 2, 4, 1 } }), "Skill at Its Highest Rank|Skill2 reached rank 4, its highest. Slot another skill before the next writ.")
Check("two at once: both named", AfterDaily({ { 1, 4, 0 }, { 2, 4, 2 } }), "Skill Ready to Morph|" .. MORPH
    .. "\nSkill2 reached rank 4, its highest. Slot another skill before the next writ.")
Check("the game tells of the rank first", AfterDaily({ { 1, 4, 0 } }, { isRankFirst = true }), "Skill Ready to Morph|" .. MORPH)
Check("another kind of quest: nothing", AfterDaily({ { 1, 4, 0 } }, { name = "The Lost Sheep", type = 1 }), "")
Passes("SK8") Passes("SK9")
Game.chat = {}
WC.settings.craftNotice = false
Check("On-Screen Notices off: no banner", AfterDaily({ { 1, 4, 0 } }), "")
Check("  but in chat", Said(MORPH))
WC.settings.craftNotice, WC.settings.dailySkillNotice, Game.chat = true, false, {}
Check("setting off: nothing", AfterDaily({ { 1, 4, 0 } }), "")
Check("  and not in chat", Said(MORPH), false)
NoMistakes("skills from daily writs")

print("\nSkills at Rolis")
-- Two master writs, so that there's something left to stop. The second goes by another name: one of each at a time.
local function TwoMasters(rankUps)
    for i, name in ipairs({ "A Masterful Feast", "A Masterful Weapon" }) do
        local quest = ZO_DeepTableCopy(Game.items[WRIT].gives)
        quest.name, quest.rankUps = name, i == 1 and rankUps or nil
        Game.AddQuest(quest)
    end
    Game.Put(BAG_BACKPACK, STEW, 16)
    Game.UpdateTasks()
    Game.Talk(ROLIS)
    Game.Wait(5)
    local left = GetNumJournalQuests()
    Game.Leave()
    Game.Wait(28)
    return left
end
WC = Login()
Game.skillRank = 4
AfterDaily({ { 1, 4, 0 } })
Check("a skill from a daily writ doesn't stop Rolis", TwoMasters(), 0)
Passes("SK4") Passes("MW2")
Check("rank 4 at Rolis stops, one is left", TwoMasters({ { 1, 4, 0 } }), 1)
Check("  with the Rolis text only", Said("Turn-ins stopped: Skill1 can be morphed now") and WritCrafterBanner.detail:GetText(),
    "Skill1: turn-ins stopped. Morph it or slot another skill, then talk to Rolis again.")
Passes("SK1")
Game.Talk(ROLIS)
Game.Wait(5)
Check("  talking to him again carries on", GetNumJournalQuests(), 0)
Game.Leave()
Game.Wait(28)
WC = Login({ craftNotice = false })
WritCrafterBanner:SetHidden(true)
Check("notices off: still stops", TwoMasters({ { 1, 4, 1 } }), 1)
Check("  without a banner", WritCrafterBanner:IsHidden())
Passes("SK7")
WC = Login({ rolisStopOnSkill = false })
Check("setting off: doesn't stop", TwoMasters({ { 1, 4, 0 } }), 0)
Game.skillRank = nil
NoMistakes("skills at Rolis")

-- New Life charity writs -------------------------------------------------------------------------------------------------------
-- A Deep Winter writ asks for a furnishing made from a plan at its own station (here a woodworking bowl) and is handed in at a
-- delivery crate; an Imperial one can ask for a dish and goes to Selvari Abello. Both quests are called "A Charitable Contribution".

print("\nCharity writs")
local BOWL, WOOD, DEEP_WINTER, IMPERIAL = 117943, 51, 52, 53   -- 117943: Rough Bowl, Common, which asks for 3
Game.items[BOWL] = { name = "Rough Bowl, Common", type = ITEMTYPE_FURNISHING }
Game.items[WOOD] = { name = "Rough Wood", type = ITEMTYPE_INGREDIENT }
Game.items[DEEP_WINTER] = { name = "Deep Winter Charity Writ", type = ITEMTYPE_MASTER_WRIT, icon = "/esoui/art/icons/newlife_writ.dds",
    gives = { name = "A Charitable Contribution", type = QUEST_TYPE_CRAFTING, master = BOWL, charity = true, description = "",   -- empty in the game, as master writs' are
        step = "Deliver the goods to any writ turn-in site.", tasks = { { text = "Craft Rough Bowl", itemId = BOWL, max = 3 } } } }
Game.items[IMPERIAL] = { name = "Imperial Charity Writ", type = ITEMTYPE_MASTER_WRIT, icon = "/esoui/art/icons/newlife_imperial.dds",
    gives = { name = "A Charitable Contribution", type = QUEST_TYPE_CRAFTING, master = BREAD, charity = true, description = "Imperial",
        step = "Deliver the goods to Selvari Abello.", tasks = { { text = "Craft Bread", itemId = BREAD, max = 12 } } } }
local SELVARI = { name = "Selvari Abello" }
local function CharityLogin(settings)
    local WC = Login(settings)
    Game.recipes[#Game.recipes + 1] = { result = BOWL, count = 1, ingredients = { WOOD }, isKnown = true, station = CRAFTING_TYPE_WOODWORKING }
    Game.Put(BAG_VIRTUAL, WOOD, 100)
    return WC
end

WC = CharityLogin()
local charitySlot = Game.Put(BAG_BACKPACK, DEEP_WINTER, 1, BOWL)
Game.bags[BAG_BACKPACK][charitySlot].count = 2
Game.Fire(EVENT_INVENTORY_SINGLE_SLOT_UPDATE, BAG_BACKPACK, charitySlot, false, 0, 0, 1)
local charity = WC.Master.Parse(Game.Link(DEEP_WINTER, BOWL))
Check("a sealed charity writ reads as a woodworking writ for 3 bowls", charity and string.format("%s %s %s", tostring(charity.craft),
    tostring(charity.required), tostring(charity.charity)), CRAFTING_TYPE_WOODWORKING .. " 3 true")
WC.Queue.Add(WC.Util.UniqueId(BAG_BACKPACK, charitySlot), Game.Link(DEEP_WINTER, BOWL))
Game.OpenStation(CRAFTING_TYPE_WOODWORKING)
Game.Wait(10)
Game.CloseStation()
Game.Wait(2)
Check("crafted at the woodworking station, 3 bowls for each of the 2 writs", (GetItemLinkStacks(Game.Link(BOWL))), 6)
WC.Rolis.AcceptCrafted(true)
Game.Wait(4)
Check("one is accepted, and it says where it's handed in", GetJournalQuestName(1) .. " " .. tostring(Said("Hand them in at a writ delivery crate")),
    "A Charitable Contribution true")
Check("  and its quest is known as a Deep Winter charity quest", WC.Master.CharityKind(1), "charity:Deep Winter Charity Writ")
Game.Talk(ROLIS)
Game.Wait(4)
Game.Leave()
Game.Wait(4)
Check("Rolis doesn't take it", GetJournalQuestName(1), "A Charitable Contribution")
Game.Talk(CRATE)
Game.Wait(4)
Check("the crate does", GetNumJournalQuests(), 0)
Game.Leave()
Game.Wait(6)
Check("then the next one is accepted", GetJournalQuestName(1) .. " " .. GetSlotStackSize(BAG_BACKPACK, charitySlot), "A Charitable Contribution 0")
-- 2026-12-29: once a Deep Winter quest (empty description) was learned, every master writ quest (also an empty
-- description) was taken for a charity quest, and Rolis handed in none.
Game.Put(BAG_BACKPACK, STEW, 8)
Game.Put(BAG_BACKPACK, WRIT, 1, STEW)
WC.Rolis.AcceptCrafted(true)
Game.Wait(6)
Check("a master writ is accepted beside the charity quest", GetNumJournalQuests(), 2)
Game.Talk(ROLIS)
Game.Wait(6)
Game.Leave()
Game.Wait(6)
Check("Rolis hands in the master writ, though a Deep Winter quest was learned", GetJournalQuestName(1) .. "|" .. GetNumJournalQuests(),
    "A Charitable Contribution|1")
NoMistakes("charity writs")

print("  a charity writ that asks for a dish")
WC = CharityLogin()
Game.Put(BAG_BACKPACK, BREAD, 12)
Game.Put(BAG_BACKPACK, IMPERIAL, 1, BREAD)
Game.Put(BAG_BACKPACK, STEW, 8)
Game.Put(BAG_BACKPACK, WRIT, 1, STEW)
WC.Rolis.AcceptCrafted(false, true)   -- as after a charity turn-in: charity writs only
Game.Wait(6)
Check("the dish charity writ is accepted on its own", GetNumJournalQuests(), 1)
WC.Rolis.AcceptCrafted(true)
Game.Wait(6)
Check("holding it doesn't stop a provisioning master writ from being accepted", GetNumJournalQuests(), 2)
Game.Talk(ROLIS)
Game.Wait(6)
Game.Leave()
Game.Wait(6)
Check("Rolis takes the master writ, not the charity writ", GetJournalQuestName(1) .. "|" .. GetJournalQuestName(2), "A Charitable Contribution|")
Game.Talk(SELVARI)
Game.Wait(4)
Game.Leave()
Game.Wait(4)
Check("Selvari Abello takes the charity writ", GetNumJournalQuests(), 0)
NoMistakes("a charity writ for a dish")

print("  an accepted charity writ and a queued one asking for the same furnishing")
WC = CharityLogin()
Game.chat = {}
Game.AddQuest(ZO_DeepTableCopy(Game.items[DEEP_WINTER].gives))
local queuedBowls = Game.Put(BAG_BACKPACK, DEEP_WINTER, 1, BOWL)
local queuedUid = WC.Util.UniqueId(BAG_BACKPACK, queuedBowls)
WC.Queue.Add(queuedUid, Game.Link(DEEP_WINTER, BOWL))
Game.OpenStation(CRAFTING_TYPE_WOODWORKING)
Game.Wait(12)
Game.CloseStation()
Game.Wait(2)
Check("  3 bowls for each, both done", GetItemLinkStacks(Game.Link(BOWL)) .. " " .. tostring(Game.quests[1].isReady) .. " "
    .. tostring(WC.Reservations.GetWritStatus(queuedUid).crafted), "6 true true")
Check("  no problem reported, and both counted as done", tostring(Said("made no progress")) .. " " .. tostring(Said("Done: 2")),
    "false true")

-- Exclusions ---------------------------------------------------------------------------------------------------------------
-- One switch decides whether a material may be used: the one the exclusions window shows (WC.Policy.IsExcluded). A provisioning
-- recipe can use an alchemy reagent; Columbine is on the shipped "too expensive" list, but its own switch (allowed) has the say.

print("\nExclusions")
WC = Login()
-- The shipped list: applied on a new install and by Reset, never read while deciding. Dibellium (139413) is on it.
Check("a new install starts with the shipped list excluded", WC.Policy.IsExcluded(139413), true)
WC.settings.excluded[139413] = nil
Check("the shipped list isn't read while deciding: without its mark, Dibellium isn't excluded", WC.Policy.IsExcluded(139413), false)
WC.Policy.SetExcluded(139413, false)   -- allowed by you
WC.Policy.SetExcluded(139413, WC.Policy.IsExcludedByDefault(139413))   -- as Reset this category does
Check("Reset puts the shipped list back, over your own mark", WC.Policy.IsExcluded(139413), true)
WC.settings.excluded[139413] = nil
local COLUMBINE, PIE = 30164, 61
Game.items[COLUMBINE] = { name = "Columbine", type = ITEMTYPE_REAGENT }
Game.items[PIE] = { name = "Blood Price Pie", type = ITEMTYPE_FOOD, quality = 4 }
Game.recipes[#Game.recipes + 1] = { result = PIE, count = 4, ingredients = { COLUMBINE, MEAT }, isKnown = true }
local pieWrit = WC.Master.FromInfo({ itemId = PIE, materialId = 0, craft = CRAFTING_TYPE_PROVISIONING, quality = 4, templateId = 0,
    setId = 0, trait = 0, style = 0, effects = 0 }, 8)
WC.Policy.SetExcluded(COLUMBINE, false)
WC.Policy.Changed()
Check("a reagent you allowed doesn't reject a provisioning writ (the window's switch decides)", WC.Rules.Evaluate(pieWrit).status, WC.Rules.OK)
WC.Policy.SetExcluded(COLUMBINE, true)
WC.Policy.Changed()
Check("excluded, it does", WC.Rules.Evaluate(pieWrit).status, WC.Rules.REJECTED)
-- The reason says what excluded it: a live price over the ceiling is "too expensive", anything else "excluded".
WC.settings.excluded[COLUMBINE] = nil   -- no mark of yours: the defaults decide
local realPriceGet = WC.Price.Get
WC.Price.Get = function(link) if GetItemLinkItemId(link) == COLUMBINE then return 480 end end
WC.settings.liveCeilings = true
WC.Policy.Changed()
Check("over the ceiling with live prices on, the writ says too expensive, with the price",
    WC.Rules.Evaluate(pieWrit).reasons[1], "Too expensive: Columbine (480 gold each, over your 300 gold ceiling)")
WC.settings.liveCeilings = false
WC.Policy.Changed()
Check("with live prices off and no mark, nothing excludes it: the shipped list isn't read while deciding",
    WC.Rules.Evaluate(pieWrit).status, WC.Rules.OK)
WC.Policy.SetExcluded(COLUMBINE, true)
WC.Policy.Changed()
Check("excluded by your mark, it says excluded, no price", WC.Rules.Evaluate(pieWrit).reasons[1], "Excluded material: Columbine")
WC.settings.excluded[COLUMBINE] = nil
WC.settings.liveCeilings = true
WC.Policy.SetExcluded(COLUMBINE, false)
WC.Policy.Changed()
Check("your own mark wins over the live price", WC.Rules.Evaluate(pieWrit).status, WC.Rules.OK)
WC.settings.liveCeilings = false
WC.Price.Get = realPriceGet
WC.Policy.SetExcluded(COLUMBINE, false)
WC.Policy.Changed()

print("  marks, defaults and an older saved file")
WC = Login()
local BUGLOSS, BEETLE, DIBELLIUM = 30160, 77583, 139413
local function Excluded(...)
    local states = {}
    for i, itemId in ipairs({ ... }) do states[i] = tostring(WC.Policy.IsExcluded(itemId)) end
    return table.concat(states, " ")
end
Check("defaults: a plant reagent allowed, a critter reagent excluded", Excluded(BUGLOSS, BEETLE), "false true")
Check("a new install excludes the shipped list, reagents too", Excluded(COLUMBINE, DIBELLIUM), "true true")
Check("Reset's defaults include the shipped list", tostring(WC.Policy.IsExcludedByDefault(COLUMBINE)) .. " "
    .. tostring(WC.Policy.IsExcludedByDefault(BUGLOSS)), "true false")
WC.Policy.SetExcluded(BUGLOSS, true)
WC.Policy.SetExcluded(BEETLE, false)
WC.Policy.SetExcluded(DIBELLIUM, false)
Check("your marks win over the defaults, reagent or not", Excluded(BUGLOSS, BEETLE, DIBELLIUM), "true false false")
WC.Policy.SetExcluded(BUGLOSS, false)
Check("and can be set back", Excluded(BUGLOSS), "false")
WC.SavedVars.SetScope(WC.SavedVars.SCOPE_CHARACTER)
WC.Policy.SetExcluded(BUGLOSS, true)
WC.SavedVars.SetScope(WC.SavedVars.SCOPE_SERVER)
Check("a character's own marks stay its own", Excluded(BUGLOSS), "false")
-- An older file: the too-expensive marks (true = excluded) and the reagents' allow list (true = allowed). A too-expensive
-- mark on a reagent never counted.
WritCrafterVars = { ["NA Megaserver"] = { ["@me"] = { ["$AccountWide"] = { settings = { shippedListApplied = true,
    expensive = { [DIBELLIUM] = true, [BEETLE] = true }, reagents = { [BUGLOSS] = false, [BEETLE] = true } } } } } }
WC = Game.Login()
Check("an older file's marks are carried over", Excluded(DIBELLIUM, BUGLOSS, BEETLE), "true true false")
Check("  into one table; the old two are gone", tostring(WC.settings.expensive) .. " " .. tostring(WC.settings.reagents), "nil nil")

-- Mimic stones: the queue window, the writ check and the smithing station all ask WC.Policy.UseMimicFor.
print("  mimic stones")
WC = Login()
local STYLE_STONE, STYLE_WRIT = 62, "|H0:item:31:1|h|h"
Game.items[STYLE_STONE] = { name = "Style Stone", type = ITEMTYPE_INGREDIENT }   -- (the made-up game has no styles)
local function Mimic() return tostring(WC.Policy.UseMimicFor(STYLE_WRIT, STYLE_STONE)) end
WC.Policy.SetExcluded(STYLE_STONE, false)
WC.settings.mimic = WC.Policy.MIMIC_NEEDED
Check("needed, allowed but none in stock: a mimic stone", Mimic(), "true")
Game.Put(BAG_VIRTUAL, STYLE_STONE, 5)
WC.Inventory.Invalidate()
Check("needed, allowed and in stock: the style material", Mimic(), "false")
WC.Policy.SetExcluded(STYLE_STONE, true)
Check("needed and excluded: a mimic stone", Mimic(), "true")
WC.settings.mimic = WC.Policy.MIMIC_NEVER
Check("never: the style material", Mimic(), "false")
WC.Policy.SetMimicChoice(STYLE_WRIT, true)
Check("this writ's own choice wins over the setting", Mimic(), "true")
WC.Policy.SetMimicChoice(STYLE_WRIT, nil)
WC.settings.mimic = WC.Policy.MIMIC_ALWAYS
Check("always: a mimic stone", Mimic(), "true")

-- Without ESO Plus, low skill, unknown recipe --------------------------------------------------------------------------------

print("\nAnother account")
WC = Login()
Game.isPlus, Game.rank = false, 12

Game.recipes[2].isKnown = false
Game.Put(BAG_BANK, FLOUR, 20)
Game.Put(BAG_BANK, HONEY, 20)
Game.AddQuest(DailyWrit())
Game.OpenStation(CRAFTING_TYPE_PROVISIONING)
Game.Wait(8)
Game.CloseStation()
Game.Wait(2)
Passes("N2")
Passes("LR1", "not seen")
Game.recipes[2].isKnown = true
Game.Fire(EVENT_RECIPE_LEARNED, 1, 2)
Game.OpenStation(CRAFTING_TYPE_PROVISIONING)
Game.Wait(8)
Game.CloseStation()
Game.Wait(2)
Passes("LR1") Passes("N2")
NoMistakes("another account")

-- Windows and badges -----------------------------------------------------------------------------------------------------------

print("\nWindows and badges")
WC = Login()
WritCrafterQueueWindow:SetHidden(false)
local label = Game.NewControl("WritCrafterQueueWindowTitle", CT_LABEL, { 120, 110, 300, 140 })
WritCrafterQueueWindow.children = { label }
WC.QueueWindow.Open()
Game.Wait(2)
Passes("LY1")
label.rect = { 850, 110, 950, 140 }
WC.QueueWindow.Open()
Game.Wait(2)
Passes("LY1", false)
local function Row(slotIndex, isShown)
    local row = Game.NewControl(nil)
    row.dataEntry = { data = { bagId = BAG_BACKPACK, slotIndex = slotIndex } }
    row.wcBadge = Game.NewControl(nil)
    row.wcBadge:SetHidden(not isShown)
    return row
end
Game.badge[WRIT] = "badge"
ZO_PlayerInventoryList:SetHidden(false)
ZO_PlayerInventoryList.activeControls = { Row(0, true) }
Game.Put(BAG_BACKPACK, WRIT, 1, STEW)
Game.Wait(3)
Passes("B3") Passes("BD1")
ZO_PlayerInventoryList.activeControls = { Row(0, false) }
Game.ShowMenu("inventory")
Game.Wait(3)
Passes("BD1", false)
NoMistakes("windows")

-- Every rule has to be able to say yes and no ------------------------------------------------------------------------------------

print("\nThe rules on made-up notes")
local function E(kind, data, t) return { k = kind, d = data, t = t or 1 } end
local function Station(craft, changes)
    local d = { craft = craft, tasks = { "Craft it" }, dailyLeft = {}, master = 0, masterLeft = 0, rewards = 0, rewardsLeft = 0, crafts = {},
        said = { "Done: 1 writ item(s) crafted." }, ms = 9000, msAfterLast = 3000, completed = 1, leaves = true, isPlus = true, rank = 50 }
    for name, value in pairs(changes or {}) do d[name] = value end
    return E("station", d)
end
local function Rules(id, good, bad)
    Check(id .. " says yes", (Judge(id, good)))
    if bad then Check(id .. " says no", (Judge(id, bad)), false) end
end
local LEFT = { dailyLeft = { "Craft it" }, msAfterLast = 9000 }
for i, craft in ipairs({ 1, 2, 6, 7, 4, 3, 5 }) do Rules("DR" .. i + 1, { Station(craft) }, { Station(craft, LEFT) }) end
Check("DR2: with a reason it isn't judged", tostring((Judge("DR2", { Station(1, { dailyLeft = { "x" }, said = { "Can't craft for a writ: no style" } }) }))), "nil")
Rules("DR2", { Station(1), Station(3, LEFT) }, { Station(1, { said = { "it made no progress on the writ" } }) })
Rules("ST0", { E("started", { stockWrong = 0, stockChecked = 9 }) }, { E("started", { stockWrong = 1, stockChecked = 9 }) })
Rules("ST1", { E("started", { missingConstants = {} }) }, { E("started", { missingConstants = { "UNIT_TYPE_INTERACTOBJ" } }) })
Rules("DR1", { E("board", { with = "x", offered = 3, accepted = 3 }) }, { E("board", { with = "x", offered = 3, accepted = 2 }) })
Rules("DR9", { Station(1) }, { Station(1, { msAfterLast = 20000 }) })
Rules("DR10", { E("turn-in", { isOn = true, freeSlots = 5, said = {}, isDone = true, quest = "q" }) },
    { E("turn-in", { isOn = true, freeSlots = 5, said = {}, isDone = false, quest = "q" }) })
Rules("DR11", { E("reward box", { opens = true, isOpened = true }) }, { E("reward box", { opens = true, isOpened = false, freeSlots = 9, name = "b" }) })
Rules("RW20", { E("turn-in", { isOn = true, freeSlots = 0, said = { "your backpack is full" }, quest = "q" }, 1),
    E("turn-in", { isOn = true, freeSlots = 3, said = {}, isDone = true, quest = "q" }, 5) },
    { E("turn-in", { isOn = true, freeSlots = 0, said = {}, quest = "q" }) })
Rules("MW1", { Station(4, { tasks = {}, master = 1 }) }, { Station(4, { tasks = {}, master = 1, masterLeft = 1, msAfterLast = 9000 }) })
local function Round(changes)
    local d = { ready = 2, done = 2, turnsIn = true, acceptsNext = true, acceptable = 1, accepted = 1, said = {}, stops = true, fullSkills = 1, rank4 = 0 }
    for name, value in pairs(changes or {}) do d[name] = value end
    return E("rolis", d)
end
Rules("MW2", { Round() }, { Round({ done = 1 }) })
Rules("MW3", { Round() }, { Round({ accepted = 0 }) })
Rules("MW3", { Round({ isCut = true }) })
Check("MW3: cut short before anything was accepted", tostring((Judge("MW3", { Round({ isCut = true, accepted = 0 }) }))), "nil")
Rules("MW4", { E("master writ accepted", { quest = "A", details = "1/2", ms = 10 }),
        Round({ startedMs = 20, details = { { quest = "A", isCrafted = true, details = "1/2" } } }) },
    { E("master writ accepted", { quest = "A", details = "1/2", ms = 10 }),
        Round({ startedMs = 20, details = { { quest = "A", isCrafted = true, details = false } } }) })
Check("MW4: details that change once crafted fail", (Judge("MW4", { E("master writ accepted", { quest = "A", details = "1/2", ms = 10 }),
    Round({ startedMs = 20, details = { { quest = "A", isCrafted = true, details = "9/9" } } }) })), false)
-- 2026-12-29: a round handing in quests from an earlier login was compared with new ones of the same name.
Check("MW4: a same-named quest accepted after the talk began isn't compared", tostring((Judge("MW4", {
    E("master writ accepted", { quest = "A", details = "1/2", ms = 30 }),
    Round({ startedMs = 20, details = { { quest = "A", isCrafted = true, details = "9/9" } } }) }))), "nil")
Check("MW2: Rolis offering 7 and taking none fails", (Judge("MW2", { Round({ ready = 7, readyKnown = 0, done = 0 }) })), false)
Rules("SK4", { Round() }, { Round({ said = { "Turn-ins stopped: x" } }) })
Rules("AX5", { E("writ from a stack", { left = 1 }, 3), E("master writ accepted", {}, 4) })
Check("AX5: moved, not used", tostring((Judge("AX5", { E("writ from a stack", { left = 1 }, 3) }))), "nil")
Rules("AX6", { Station(4, { master = 1, crafts = { { unknownReagents = 3 } } }) }, { Station(4, { master = 1, said = { "it doesn't match the writ" } }) })
Rules("AX2", { Station(4, { discoverBefore = 3, discoverAfter = 0 }) }, { Station(4, { discoverBefore = 3, discoverAfter = 3 }) })
Check("AX2: nothing was unknown", tostring((Judge("AX2", { Station(4) }))), "nil")
local function Rank(changes)
    local d = { rank = 4, during = "rolis", stops = true, notices = true, said = { "Turn-ins stopped: x" }, banner = "Skill Ready to Morph" }
    for name, value in pairs(changes) do d[name] = value end
    if changes.noBanner then d.banner = nil end
    return E("rank up", d)
end
Rules("SK1", { Rank({}) }, { Rank({ noBanner = true }) })
Rules("SK7", { Rank({ notices = false, noBanner = true }) }, { Rank({ notices = false }) })
Rules("SK8", { Rank({ during = "daily", tells = true }) }, { Rank({ during = "daily", tells = true, noBanner = true }) })
Rules("SK9", { Rank({ rank = 3, noBanner = true }) }, { Rank({ rank = 3 }) })
-- One turn-in can raise several skills at once: a rank 3 beside a rank 4 sees the rank 4's banner.
local together = Rank({ rank = 3 })
together.t = 5
local four = Rank({})
four.t = 5
Check("SK9: a rank 3 beside a rank 4 isn't judged", tostring((Judge("SK9", { together, four }))), "nil")
local function Paid(changes)
    local d = { crafting = 1, other = 0, gold = 362, vouchers = 6, countedGold = 362, countedVouchers = 6, goldAction = "deposit", voucherAction = "deposit" }
    for name, value in pairs(changes or {}) do d[name] = value end
    return E("paid", d)
end
Rules("WG1", { Paid() }, { Paid({ countedGold = 0 }) })
Rules("WG6", { Paid({ crafting = 0, other = 1, countedGold = 0 }) }, { Paid({ crafting = 0, other = 1 }) })
Rules("WV2", { Paid({ voucherAction = "leave", countedVouchers = 0 }) }, { Paid({ voucherAction = "leave" }) })
local function Bank(kind, changes)
    local d = { isSure = true, ms = 9000, goldWanted = 5, gold = 5, vouchersWanted = 1, vouchers = 1, deposits = 2, depositsLeft = 0, writItems = 1,
        writItemsLeft = 0, takes = true, freeSlots = 5, freeBankSlots = 5, isPlus = false, fetch = 1, fetchLeft = 0, goldCounted = 5, vouchersCounted = 1,
        goldLeft = 0, vouchersLeft = 0 }
    for name, value in pairs(changes or {}) do d[name] = value end
    return E(kind, d)
end
Rules("WG8", { Bank("bank") }, { Bank("bank", { gold = 9 }) })
Rules("BK1", { Bank("bank") }, { Bank("bank", { depositsLeft = 1 }) })
Rules("BK2", { Bank("bank") }, { Bank("bank", { writItemsLeft = 1 }) })
Rules("N1", { Bank("bank") }, { Bank("bank", { fetchLeft = 1 }) })
Rules("WV3", { Bank("storage chest", { gold = 0, vouchers = 0, goldLeft = 5, vouchersLeft = 1 }) }, { Bank("storage chest") })
Rules("BK3", { E("merchant", { sales = 1, salesLeft = 0, ms = 9000 }) }, { E("merchant", { sales = 1, salesLeft = 1, ms = 9000 }) })
-- 2026-12-29: finished faster than the waiting time, so it went unjudged.
Check("BK3: all sold quickly is judged", (Judge("BK3", { E("merchant", { sales = 4, salesLeft = 0, ms = 2506 }) })), true)
Check("BK3: some left, quickly, isn't judged yet", tostring((Judge("BK3", { E("merchant", { sales = 4, salesLeft = 2, ms = 2506 }) }))), "nil")
Rules("DC1", { Station(1, { rewards = 2 }) }, { Station(1, { rewards = 2, rewardsLeft = 2 }) })
Check("DC1: all taken apart quickly is judged", (Judge("DC1", { Station(0, { rewards = 5, ms = 1942 }) })), true)
Check("DC1: some left, quickly, isn't judged yet", tostring((Judge("DC1", { Station(0, { rewards = 5, rewardsLeft = 2, ms = 1942 }) }))), "nil")
Rules("B3", { E("first writ", { isOnScreen = true, wanted = true, shown = true }) }, { E("first writ", { isOnScreen = true, wanted = true, shown = false }) })
Rules("EV1", { E("reward box", { opens = true, number = 1, itemId = 1, quest = "q", isOpened = true }), E("reward box", { opens = true, number = 2,
    itemId = 2, quest = "q", isOpened = true, name = "b" }) }, { E("reward box", { opens = true, number = 1, itemId = 1, quest = "q", isOpened = true }),
    E("reward box", { opens = true, number = 2, itemId = 2, quest = "q", isOpened = false, freeSlots = 9, name = "b" }) })
Rules("EV2", { E("other crafting quest done", { quest = "q" }) })
Rules("N2", { Station(1, { isPlus = false, crafts = { { onlyInBank = 1 } } }) }, { Station(1, { isPlus = false, crafts = { { onlyInBank = 1 } },
    dailyLeft = { "x" }, msAfterLast = 9000 }) })
Rules("N3", { E("started", { isPlus = false, stockWrong = 0, craftBag = 0 }) }, { E("started", { isPlus = false, stockWrong = 0, craftBag = 3 }) })
Rules("L1", { Station(3, { rank = 9 }) }, { Station(3, { rank = 9, dailyLeft = { "x" }, said = { "please report this" } }) })
Rules("L2", { Station(4, { rank = 9 }), Station(5, { rank = 9 }) }, { Station(4, { rank = 9, dailyLeft = { "x" }, said = { "please report this" } }) })
Rules("L3", { Station(1, { rank = 9 }) }, { Station(1, { rank = 9, dailyLeft = { "x" }, said = { "please report this" } }) })
Check("L3: a character at the highest rank doesn't count", tostring((Judge("L3", { Station(1) }))), "nil")

-- The real report reads it.
print("\nThe report")
WC = Login()
local file = assert(io.open("tests/saved.tmp", "wb"))
local function Write(value, indent)
    if type(value) ~= "table" then return type(value) == "string" and string.format("%q", value) or tostring(value) end
    local parts = {}
    for key, inner in pairs(value) do parts[#parts + 1] = "[" .. (type(key) == "string" and string.format("%q", key) or key) .. "]=" .. Write(inner) end
    return "{" .. table.concat(parts, ",") .. "}"
end
file:write("AddonTestLogVars=" .. Write(AddonTestLogVars))
file:close()
local pipe = io.popen("luajit ../addontestlog/report.lua tests/rules.lua tests/saved.tmp")
local report = pipe:read("*a")
pipe:close()
os.remove("tests/saved.tmp")
Check("it judges this addon", report:find("WritCrafter: 1 sessions", 1, true) ~= nil and report:find("PASSED (2)", 1, true) ~= nil)   -- ST0 and ST1


-- Every game constant asked for is one the game has (tests\constants.lua).
print("\nGame constants")
local unknown = {}
for name in pairs(Game.unknownConstants) do unknown[#unknown + 1] = name end
table.sort(unknown)
Check("every one used is in tests\\constants.lua" .. (#unknown > 0 and ": not " .. table.concat(unknown, ", ") or ""), #unknown, 0)

print(failures == 0 and "\nAll passed" or "\n" .. failures .. " FAILED")
os.exit(failures == 0 and 0 or 1)
