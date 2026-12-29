-- What counts as passed in the game, from what tests\WritCrafterTests wrote down. Read by addontestlog\report.lua.
-- The numbers are those of the page Test Plan in BookStack, book WritCrafter.

local BLACKSMITHING, CLOTHING, ENCHANTING, ALCHEMY, PROVISIONING, WOODWORKING, JEWELRY = 1, 2, 3, 4, 5, 6, 7
local NAMES = { "Blacksmithing", "Clothing", "Enchanting", "Alchemy", "Provisioning", "Woodworking", "Jewelry" }

-- Judges all entries of a kind: nil when there are none, false when one is bad.
local function Every(session, kind, IsWanted, IsGood, Describe)
    local found = session:All(kind, IsWanted)
    if #found == 0 then return nil end
    for _, data in ipairs(found) do
        if not IsGood(data) then return false, Describe and Describe(data) end
    end
    return true, string.format("%d seen", #found)
end

local function Has(said, text)
    for _, line in ipairs(said or {}) do if line:find(text, 1, true) then return line end end
    return nil
end

local function List(values) return table.concat(values or {}, "; ") end

-- Why something wasn't made, as WritCrafter said it: then it isn't a mistake that it's missing.
local function GetReason(said)
    return Has(said, "Can't craft for a writ") or Has(said, "Skipped a writ") or Has(said, "Crafting stopped")
end
-- What it should never say.
local function GetMistake(said) return Has(said, "made no progress on the writ") or Has(said, "please report this") end

local function IsDaily(d) return #(d.tasks or {}) > 0 end
local function IsDone(d) return #(d.dailyLeft or {}) == 0 and d.masterLeft == 0 end

local function DescribeStation(d)
    return string.format("%s: %s", NAMES[d.craft] or "Station", GetMistake(d.said) or GetReason(d.said)
        or #(d.dailyLeft or {}) > 0 and "left over: " .. List(d.dailyLeft) or "nothing said")
end

-- Leaving before it's done isn't a mistake, and neither is what it gave a reason for.
local function IsStationRight(d)
    if GetMistake(d.said) then return false end
    return IsDone(d) or GetReason(d.said) ~= nil or d.isRunning or (d.msAfterLast or d.ms) < 2500
end

local function DailyAt(craft)
    return function(session)
        local verdict, text = Every(session, "station", function(d) return d.craft == craft and IsDaily(d) end, IsStationRight, DescribeStation)
        if verdict ~= true then return verdict, text end
        -- Only refused or left early shows nothing.
        local done = session:First("station", function(d) return d.craft == craft and IsDaily(d) and #d.dailyLeft == 0 end)
        if done then return true, List(done.tasks) end
    end
end

local function AfterRank4(during, IsWanted)
    return function(d) return d.rank >= 4 and d.during == during and IsWanted(d) end
end
local function IsSkillBanner(d) return d.banner ~= nil and not d.banner:find("craft everything", 1, true) end

-- Only on characters below the highest rank, or without ESO Plus.
local function OnAltAccount(IsWanted)
    return function(session)
        local done = session:First("station", function(d) return IsWanted(d) and #d.tasks > 0 and #d.dailyLeft == 0 and not GetMistake(d.said) end)
        if done then return true, List(done.tasks) end
        local wrong = session:First("station", function(d) return IsWanted(d) and GetMistake(d.said) end)
        if wrong then return false, DescribeStation(wrong) end
    end
end

local tests = {
    { id = "ST0", what = "Starts, and its stock counts agree with the game's", Check = function(session)
        return Every(session, "started", function(d) return d.stockChecked > 0 end, function(d) return d.stockWrong == 0 end,
            function(d) return d.stockWrong .. " of " .. d.stockChecked .. " counts differ" end)
    end },
    { id = "ST1", what = "Every undocumented game constant WritCrafter relies on exists", Check = function(session)
        return Every(session, "started", function(d) return d.missingConstants ~= nil end, function(d) return #d.missingConstants == 0 end,
            function(d) return "missing: " .. List(d.missingConstants) end)
    end },

    -- Daily run
    { id = "DR1", what = "Writ boards: every writ that's ticked is accepted", Check = function(session)
        return Every(session, "board", function(d) return not d.isJournalFull end, function(d) return d.accepted >= d.offered end,
            function(d) return string.format("%d of %d accepted at %s", d.accepted, d.offered, d.with) end)
    end },
}
for i, craft in ipairs({ BLACKSMITHING, CLOTHING, WOODWORKING, JEWELRY, ALCHEMY, ENCHANTING, PROVISIONING }) do
    tests[#tests + 1] = { id = "DR" .. i + 1, what = "Daily writ made: " .. NAMES[craft], Check = DailyAt(craft) }
end

local more = {
    { id = "DR9", what = "Leaves the station by itself when all is done", Check = function(session)
        return Every(session, "station", function(d)
            return d.leaves and d.completed > 0 and d.rewards == 0 and IsDone(d) and not GetReason(d.said) and Has(d.said, "Done:") ~= nil
        end, function(d) return (d.msAfterLast or 0) < 8000 end, function(d) return math.floor(d.msAfterLast / 1000) .. " s after the last item" end)
    end },
    { id = "DR10", what = "Delivery crates: writs are handed in by themselves", Check = function(session)
        return Every(session, "turn-in", function(d) return d.isOn and d.freeSlots > 0 and not Has(d.said, "Not turning in") end,
            function(d) return d.isDone end, function(d) return d.quest .. " wasn't finished" end)
    end },
    { id = "DR11", what = "Reward boxes open by themselves", Check = function(session)
        -- With a full backpack, or while busy all the time, they rightly stay.
        return Every(session, "reward box", function(d) return d.opens and (d.isOpened or d.freeSlots >= 4 and not d.wasBusy) end,
            function(d) return d.isOpened end, function(d) return d.name .. " is still there" end)
    end },
    { id = "OC4", what = "Something was missing, was fetched, and is made at the next visit", Check = function(session)
        local visits = session:All("station")
        for i, first in ipairs(visits) do
            if GetReason(first.said) and #first.dailyLeft > 0 then
                for j = i + 1, #visits do
                    local later = visits[j]
                    if later.craft == first.craft and IsDaily(later) and #later.dailyLeft == 0 then return true, List(first.dailyLeft) end
                end
            end
        end
    end },
    { id = "RW20", what = "Backpack full at the crate: says so, and hands it in later", Check = function(session)
        local full = session:First("turn-in", function(d) return d.isOn and d.freeSlots == 0 end)
        if not full then return nil end
        if not full.isDone and not Has(full.said, "backpack is full") then return false, full.quest .. ": nothing was said" end
        if full.isDone then return nil end
        if session:First("turn-in", function(d) return d.quest == full.quest and d.isDone and d.at > full.at end) then return true, full.quest end
    end },

    -- Master writs
    { id = "MW1", what = "Queued and accepted master writs are made", Check = function(session)
        local verdict, text = Every(session, "station", function(d) return d.master > 0 end, IsStationRight, DescribeStation)
        if verdict ~= true then return verdict, text end
        local done = session:First("station", function(d) return d.master > 0 and d.masterLeft == 0 end)
        if done then return true, text end
    end },
    { id = "MW2", what = "Rolis: everything that's ready is handed in", Check = function(session)
        return Every(session, "rolis", function(d) return d.turnsIn and d.ready > 0 and not Has(d.said, "Turn-ins stopped") end,
            function(d) return d.done >= d.ready end, function(d)
                return string.format("%d of %d handed in (WritCrafter knew of %s as ready)", d.done, d.ready, tostring(d.readyKnown))
            end)
    end },
    -- About the game, for a planned change (Design Decisions, "Quest identity"): WritCrafter could know an
    -- accepted master writ by its own details only if the game still gives them once the task is crafted.
    { id = "MW4", what = "Game: a crafted master writ quest keeps its details until it's handed in", Check = function(session)
        -- Compared only with what was accepted before that talk with Rolis began: a quest handed in then
        -- may be an earlier one of the same name, accepted in another login.
        local accepts = session:All("master writ accepted", function(d) return d.details and d.ms end)
        local seen = 0
        for _, round in ipairs(session:All("rolis", function(d) return d.details ~= nil and d.startedMs end)) do
            for _, q in ipairs(round.details) do
                if q.isCrafted then
                    local before, matches = 0, false
                    for _, a in ipairs(accepts) do
                        if a.quest == q.quest and a.ms < round.startedMs then
                            before = before + 1
                            matches = matches or a.details == q.details
                        end
                    end
                    if before > 0 then
                        seen = seen + 1
                        if not q.details then return false, q.quest .. ": no details once crafted" end
                        if not matches then return false, q.quest .. ": details changed to " .. q.details end
                    end
                end
            end
        end
        if seen > 0 then return true, seen .. " crafted quests kept their details" end
    end },
    { id = "MW3", what = "Rolis: the next writs are accepted afterwards", Check = function(session)
        -- A round cut short by the next talk is only judged if it had already accepted something: the
        -- accepting may simply not have finished.
        return Every(session, "rolis", function(d) return d.acceptsNext and d.done > 0 and (d.acceptable or 0) > 0 and (not d.isCut or d.accepted > 0) end,
            function(d) return d.accepted > 0 end, function(d) return d.acceptable .. " could be accepted, none was" end)
    end },
    { id = "AX5", what = "A stack of the same writ is accepted one at a time", Check = function(session)
        for _, used in ipairs(session:All("writ from a stack")) do
            if session:First("master writ accepted", function(d) return d.at >= used.at and d.at - used.at < 8 end) then
                return true, used.left .. " left in the stack"
            end
        end
    end },
    { id = "AX6", what = "Alchemy writ made although all its reagents have undiscovered traits", Check = function(session)
        local function IsIt(d)
            if d.craft ~= ALCHEMY or d.master == 0 then return false end
            for _, craft in ipairs(d.crafts or {}) do if craft.unknownReagents >= 3 then return true end end
            return Has(d.said, "doesn't match the writ") ~= nil
        end
        return Every(session, "station", IsIt, function(d) return not Has(d.said, "doesn't match the writ") and not GetMistake(d.said) end,
            DescribeStation)
    end },
    { id = "AX2", what = "Crafting with undiscovered traits discovers them", Check = function(session)
        -- Only crafts whose result shows an undiscovered trait (discoverBefore, see WritCrafterTests' OnCrafting): a trait a
        -- craft doesn't use can't be discovered by it.
        return Every(session, "station", function(d) return d.craft == ALCHEMY and (d.discoverBefore or 0) > 0 and d.completed > 0 end,
            function(d) return d.discoverAfter < d.discoverBefore end, function(d) return d.discoverAfter .. " are still unknown" end)
    end },

    -- Levelling skills with writs
    { id = "SK1", what = "Skill reaches rank 4 at Rolis: banner, and turning in stops", Check = function(session)
        return Every(session, "rank up", AfterRank4("rolis", function(d) return d.stops and d.notices end),
            function(d) return IsSkillBanner(d) and Has(d.said, "Turn-ins stopped") ~= nil end,
            function(d) return "banner: " .. tostring(d.banner) .. ", said: " .. List(d.said) end)
    end },
    { id = "SK4", what = "A skill that already was at rank 4 stops nothing", Check = function(session)
        return Every(session, "rolis", function(d) return d.stops and (d.fullSkills or 0) > 0 and d.rank4 == 0 and d.done > 0 end,
            function(d) return not Has(d.said, "Turn-ins stopped") end, function() return "it stopped" end)
    end },
    { id = "SK7", what = "Rank 4 at Rolis with On-Screen Notices off: only in chat", Check = function(session)
        return Every(session, "rank up", AfterRank4("rolis", function(d) return d.stops and not d.notices end),
            function(d) return not IsSkillBanner(d) and Has(d.said, "Turn-ins stopped") ~= nil end,
            function(d) return "banner: " .. tostring(d.banner) end)
    end },
    { id = "SK8", what = "Rank 4 from a daily writ: banner", Check = function(session)
        -- "tells" is the setting dailySkillNotice; without it that isn't built yet.
        return Every(session, "rank up", AfterRank4("daily", function(d) return d.tells and d.notices end), IsSkillBanner,
            function() return "no banner" end)
    end },
    { id = "SK9", what = "Ranks below 4 show no banner", Check = function(session)
        -- One turn-in can raise several skills at once; a lower rank beside a rank 4 sees that one's banner.
        local function BesideRank4(d)
            return session:First("rank up", function(other) return other.rank >= 4 and math.abs(other.at - d.at) < 3 end) ~= nil
        end
        return Every(session, "rank up", function(d) return d.rank < 4 and (d.stops ~= nil or d.tells ~= nil) and not BesideRank4(d) end,
            function(d) return not IsSkillBanner(d) end, function(d) return "rank " .. d.rank .. ": " .. tostring(d.banner) end)
    end },

    -- Gold, vouchers, bank, merchant
    { id = "WG1", what = "Gold from writs is counted to the coin", Check = function(session)
        return Every(session, "paid", function(d) return d.crafting > 0 and d.other == 0 and d.gold > 0 and d.goldAction == "deposit" end,
            function(d) return d.countedGold == d.gold end, function(d) return string.format("paid %d, counted %d", d.gold, d.countedGold) end)
    end },
    { id = "WG6", what = "Gold from an ordinary quest isn't counted", Check = function(session)
        return Every(session, "paid", function(d) return d.other > 0 and d.crafting == 0 and d.gold > 0 end,
            function(d) return d.countedGold == 0 end, function(d) return d.countedGold .. " gold was counted" end)
    end },
    { id = "WG8", what = "The bank gets exactly what was counted, gold and vouchers", Check = function(session)
        return Every(session, "bank", function(d) return d.isSure and d.ms >= 1500 and (d.goldWanted > 0 or d.vouchersWanted > 0) end,
            function(d) return d.gold == d.goldWanted and d.vouchers == d.vouchersWanted end,
            function(d) return string.format("%d of %d gold, %d of %d vouchers", d.gold, d.goldWanted, d.vouchers, d.vouchersWanted) end)
    end },
    { id = "WV2", what = "Writ Vouchers on Keep on Character: none counted", Check = function(session)
        return Every(session, "paid", function(d) return d.crafting > 0 and d.vouchers > 0 and d.voucherAction == "leave" end,
            function(d) return d.countedVouchers == 0 end, function(d) return d.countedVouchers .. " were counted" end)
    end },
    { id = "WV3", what = "A house storage chest takes no gold or vouchers", Check = function(session)
        return Every(session, "storage chest", function(d) return d.isSure and d.goldCounted + d.vouchersCounted > 0 end,
            function(d) return d.gold == 0 and d.vouchers == 0 and d.goldLeft == d.goldCounted and d.vouchersLeft == d.vouchersCounted end,
            function(d) return string.format("%d gold counted before, %d after", d.goldCounted, d.goldLeft) end)
    end },
    { id = "BK1", what = "Rewards to deposit all go into the bank", Check = function(session)
        return Every(session, "bank", function(d) return d.deposits > 0 and d.ms >= 1000 + d.deposits * 600 and d.freeBankSlots > 0 end,
            function(d) return d.depositsLeft == 0 end, function(d) return d.depositsLeft .. " of " .. d.deposits .. " are left" end)
    end },
    { id = "BK2", what = "Items for master writs come out of the bank", Check = function(session)
        return Every(session, "bank", function(d) return d.takes and d.writItems > 0 and d.ms >= 2500 and d.freeSlots > 0 end,
            function(d) return d.writItemsLeft == 0 end, function(d) return d.writItemsLeft .. " of " .. d.writItems .. " are left" end)
    end },
    { id = "BK3", what = "Rewards to sell are all sold at the merchant", Check = function(session)
        -- Judged once all are sold, however quick, or once there was time for each sale.
        return Every(session, "merchant", function(d) return d.salesLeft == 0 or d.ms >= 1000 + d.sales * 600 end,
            function(d) return d.salesLeft == 0 end, function(d) return d.salesLeft .. " of " .. d.sales .. " are left" end)
    end },
    { id = "DC1", what = "Rewards to deconstruct are taken apart, or it says what's wrong (DC7)", Check = function(session)
        -- Judged once all are taken apart, however quick, or after 9 seconds.
        return Every(session, "station", function(d) return d.rewards > 0 and (d.rewardsLeft == 0 or d.ms >= 9000) end,
            function(d) return d.rewardsLeft == 0 or GetMistake(d.said) ~= nil or GetReason(d.said) ~= nil end,
            function(d) return d.rewardsLeft .. " of " .. d.rewards .. " are left and nothing was said" end)
    end },

    -- Badges and windows
    { id = "BD1", what = "Badges on the rows match what WritCrafter knows", Check = function(session)
        return Every(session, "badges", nil, function(d) return #d.wrong == 0 end, function(d) return d.menu .. ": " .. List(d.wrong) end)
    end, look = "Badges sit well on the icons and don't cover those of other add-ons" },
    { id = "B3", what = "First sealed writ on a character without any gets its badge at once", Check = function(session)
        return Every(session, "first writ", function(d) return d.isOnScreen and d.wanted end, function(d) return d.shown end,
            function() return "no badge" end)
    end },
    { id = "LY1", what = "Queue and exclusions windows: nothing outside, no text cut off", Check = function(session)
        return Every(session, "layout", nil, function(d) return #d.outside == 0 and #d.cutOff == 0 end,
            function(d) return d.window .. ": outside " .. List(d.outside) .. ", cut off " .. List(d.cutOff) end)
    end },

    -- Events
    { id = "EV1", what = "Event box from a daily writ opens too", Check = function(session)
        for _, box in ipairs(session:All("reward box", function(d) return d.opens and d.number > 1 end)) do
            local first = session:First("reward box", function(d) return d.quest == box.quest and d.number == 1 end)
            if first and first.itemId ~= box.itemId then
                if box.isOpened then return true, box.name end
                if box.freeSlots >= 4 and not box.wasBusy then return false, box.name .. " is still there" end
            end
        end
    end },
    { id = "EV2", what = "Another quest the game lists as crafting was finished", Check = function(session)
        local done = session:First("other crafting quest done")
        if done then return true, done.quest end
    end },

    -- Characters without ESO Plus or with low skills
    { id = "N1", what = "No ESO Plus: the reagent a daily asks for comes out of the bank", Check = function(session)
        return Every(session, "bank", function(d) return not d.isPlus and d.fetch > 0 and d.ms >= 2500 and d.freeSlots > 0 end,
            function(d) return d.fetchLeft == 0 end, function(d) return d.fetchLeft .. " still in the bank" end)
    end },
    { id = "N2", what = "No ESO Plus: crafts with materials that are only in the bank", Check = function(session)
        return Every(session, "station", function(d)
            if d.isPlus then return false end
            for _, craft in ipairs(d.crafts or {}) do if craft.onlyInBank > 0 then return true end end
            return false
        end, IsStationRight, DescribeStation)
    end },
    { id = "N3", what = "No ESO Plus: stock counts agree, craft bag empty", Check = function(session)
        return Every(session, "started", function(d) return not d.isPlus end, function(d) return d.stockWrong == 0 and d.craftBag == 0 end,
            function(d) return string.format("%d differ, %d in the craft bag", d.stockWrong, d.craftBag) end)
    end },
    { id = "L1", what = "Low skill: enchanting daily", Check = OnAltAccount(function(d) return d.craft == ENCHANTING and (d.rank or 50) < 50 end) },
    { id = "L2", what = "Low skill: alchemy and provisioning dailies", Check = function(session)
        local texts = {}
        for i, craft in ipairs({ ALCHEMY, PROVISIONING }) do
            local verdict, text = OnAltAccount(function(d) return d.craft == craft and (d.rank or 50) < 50 end)(session)
            if not verdict then return verdict, text end
            texts[i] = text
        end
        return true, List(texts)
    end },
    { id = "L3", what = "Low skill: a smithing daily", Check = OnAltAccount(function(d)
        return (d.craft == BLACKSMITHING or d.craft == CLOTHING or d.craft == WOODWORKING or d.craft == JEWELRY) and (d.rank or 50) < 50
    end) },
    { id = "LR1", what = "Unknown recipe: nothing made; after learning it, made at the next visit", Check = function(session)
        for _, learned in ipairs(session:All("learned", function(d) return d.what ~= "style" end)) do
            local before = session:First("station", function(d) return d.craft == PROVISIONING and d.at < learned.at and #(d.dailyLeft or {}) > 0 end)
            local after = session:First("station", function(d) return d.craft == PROVISIONING and d.at > learned.at and IsDaily(d) end)
            if before and after then return #after.dailyLeft == 0, DescribeStation(after) end
        end
    end },
}
for _, test in ipairs(more) do tests[#tests + 1] = test end

return { name = "WritCrafter", tests = tests }
