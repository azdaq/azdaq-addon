-- AZDAQ: records auction house full scans for the AZDAQ price chart website.
--
-- It does not start scans on its own unless the player turns on "打开拍卖行时自动扫描"
-- (off by default, see Market.lua). Whenever any full scan finishes (Auctionator,
-- DungeonsForever, or "/azdaq scan"), the game fires REPLICATE_ITEM_LIST_UPDATE; AZDAQ
-- reads that shared buffer, aggregates prices per item, and keeps the last N scans in
-- AZDAQ_DB. Seller names are never stored. Data reaches disk on /reload or logout, where
-- the azdaq-import tool picks it up.
--
-- Written for the WoW Lua 5.1 runtime (no goto, no //, no bit operators).

local ADDON_NAME, ns = ...
ns = ns or {}

local A = {}
ns.AZDAQ = A
_G.AZDAQ = A -- handy for /dump AZDAQ.state

A.VERSION = "0.5.0"
A.FORMAT = 1 -- layout of AZDAQ_DB; azdaq-import checks it

A.DEFAULTS = {
    keep = 24,    -- scans kept per account (oldest dropped first)
    maxDepth = 8, -- price levels kept per item (cheapest first)
    -- 0.5.0: everything below is edited in 设置选项 → 插件 → 艾斯达克 (Options.lua)
    autoScan = false,        -- start a full scan when the auction house opens
    speed = 1,               -- how fast a finished scan is read: 1 标准, 2 高速, 3 极速
    fillAuctionator = false, -- after our own scan, write the prices into Auctionator's price list
    tipMin = true,           -- mouse-over lines
    tipLowAvg = false,
    tipVendor = true,
    tipChange = true,
    tipQty = true,
    tipTrend = true,
    vendorHint = true,       -- at a merchant: point out bag items that sell better to the merchant
    vendorPct = 95,          -- ...when merchant price >= auction price * vendorPct%
}
A.SPEEDS = { 1, 3, 8 }  -- SLICE_ROWS multiplier per speed setting
A.QUIET_SEC = 1.5    -- wait this long after the last buffer update before reading
A.SLICE_ROWS = 1500  -- rows read per frame, so a 50,000-row scan does not freeze the game
A.REPEAT_GUARD = 600 -- the same buffer seen again within 10 minutes is not a new scan
A.COOLDOWN = 900     -- the game allows one full scan per ~15 minutes, shared by all addons
A.WAIT_MAX = 300     -- after our scan request, show "waiting for data" at most this long
A.NAME_BATCH = 40      -- item-info requests per step when filling in missing names
A.NAME_INTERVAL = 0.25 -- seconds between steps (~160 items/s: gentle on the client and server)
A.NAME_SETTLE = 8      -- seconds to wait for the last answers before reading names
A.NAME_ROUNDS = 3      -- retry what is still missing, while a round keeps finding new names
A.TIP_BATCH = 40       -- item tooltips read (or requested) per step, same pace as names
A.TIP_INTERVAL = 0.25  -- seconds between steps (~160 items/s: gentle on the client and server)
A.TIP_VERSION = 1      -- bump to re-read every tooltip after changing how lines are captured
A.TIP_MAX_LINES = 30
A.TIP_ROUNDS = 3       -- ask the game to load unread items and retry, while a round still finds some

A.state = { ahOpen = false, reading = false }

local floor, tsort, tremove = math.floor, table.sort, table.remove

local FACTION_NAMES = { A = "联盟", H = "部落", N = "中立" }

------------------------------------------------------------------------
-- output
------------------------------------------------------------------------

local function say(msg)
    local frame = DEFAULT_CHAT_FRAME
    if frame and frame.AddMessage then
        frame:AddMessage("|cffe2b558AZDAQ|r " .. tostring(msg))
    end
end
A.Say = say

local function commas(n)
    n = floor(n or 0)
    if BreakUpLargeNumbers then
        return BreakUpLargeNumbers(n)
    end
    local s = tostring(n)
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

------------------------------------------------------------------------
-- saved data
------------------------------------------------------------------------

-- OlderThan reports whether a saved addon version ("0.4.1") is before major.minor.patch.
-- Anything that is not a version string is not older.
function A.OlderThan(version, major, minor, patch)
    if type(version) ~= "string" then return false end
    local a, b, c = version:match("^(%d+)%.(%d+)%.(%d+)")
    if not a then return false end
    a, b, c = tonumber(a), tonumber(b), tonumber(c)
    if a ~= major then return a < major end
    if b ~= minor then return b < minor end
    return c < patch
end

-- InitDB makes AZDAQ_DB well-formed. A newer or unknown layout is replaced, not guessed at.
function A.InitDB()
    local db = AZDAQ_DB
    if type(db) ~= "table" or db.format ~= A.FORMAT then
        db = { format = A.FORMAT, snapshots = {}, settings = {} }
    end
    if type(db.snapshots) ~= "table" then db.snapshots = {} end
    if type(db.settings) ~= "table" then db.settings = {} end
    if type(db.tooltips) ~= "table" then db.tooltips = {} end -- [itemID] = { v, t, lines }, shared by all scans
    -- Up to 0.4.1 the default was 12 scans, and that default was written into the saved
    -- settings. Raise it for players who never chose a number themselves: a long session
    -- without /reload then keeps more of its scans. (A deliberately chosen 12 cannot be told
    -- apart from the old default; /azdaq keep 12 sets it again.)
    -- Saved data without a version is from before versions were recorded: also old.
    if db.settings.keep == 12 and (db.addonVersion == nil or A.OlderThan(db.addonVersion, 0, 4, 2)) then
        db.settings.keep = A.DEFAULTS.keep
    end
    for k, v in pairs(A.DEFAULTS) do
        if type(db.settings[k]) ~= type(v) then db.settings[k] = v end
    end
    db.addonVersion = A.VERSION
    AZDAQ_DB = db
    A.db = db
    return db
end

local function settings()
    return (A.db or A.InitDB()).settings
end
A.Settings = settings

-- Store appends a snapshot and drops the oldest beyond the "keep" setting.
function A.Store(snap)
    local db = A.db or A.InitDB()
    db.snapshots[#db.snapshots + 1] = snap
    local keep = settings().keep
    while #db.snapshots > keep do
        tremove(db.snapshots, 1)
    end
end

------------------------------------------------------------------------
-- where are we: market and auction house
------------------------------------------------------------------------

-- MarketKey matches DungeonsForever's key without the faction part, so data from both
-- addons lands in the same AZDAQ market: "forever:<region>:<PvP><RP><Hardcore>".
function A.MarketKey()
    local region = GetCurrentRegion and GetCurrentRegion()
    local rules = C_GameRules
    local ids = Enum and Enum.GameRule
    if type(region) == "number" and rules and rules.IsGameRuleActive and ids
        and ids.PvPRuleset and ids.RPRuleset and ids.HardcoreRuleset then
        local function bit(id)
            local ok, v = pcall(rules.IsGameRuleActive, id)
            return (ok and v == true) and "1" or "0"
        end
        return "forever:" .. region .. ":" .. bit(ids.PvPRuleset) .. bit(ids.RPRuleset) .. bit(ids.HardcoreRuleset)
    end
    -- Fallback for clients without game rules: one market per realm.
    local realm = (GetRealmName and GetRealmName()) or "unknown"
    return "realm:" .. tostring(region or 0) .. ":" .. realm:gsub(":", "_")
end

local function playerFaction()
    local f = UnitFactionGroup and UnitFactionGroup("player")
    if f == "Alliance" then return "A" end
    if f == "Horde" then return "H" end
    return nil
end

-- DetectAuctionHouse decides which auction house is open by asking the auctioneer.
-- Faction auctioneers belong to Alliance or Horde; the goblins in Booty Bay, Gadgetzan
-- and Everlook belong to neither, which means the neutral auction house.
function A.DetectAuctionHouse()
    local npcFaction = UnitFactionGroup and UnitFactionGroup("npc")
    if npcFaction == "Alliance" then return "A", "auctioneer" end
    if npcFaction == "Horde" then return "H", "auctioneer" end
    local npc = UnitGUID and UnitGUID("npc")
    if type(npc) == "string" and npc ~= "" then
        return "N", "auctioneer has no faction"
    end
    return playerFaction(), "no auctioneer target; using your faction"
end
A.PlayerFaction = playerFaction

------------------------------------------------------------------------
-- reading the replicate buffer
------------------------------------------------------------------------

local function ownNames()
    local names = {}
    local name, realm
    if UnitFullName then name, realm = UnitFullName("player") end
    if not name and UnitName then name = UnitName("player") end
    if (not realm or realm == "") and GetRealmName then realm = GetRealmName() end
    if type(name) == "string" and name ~= "" then
        names[name:lower()] = true
        if type(realm) == "string" and realm ~= "" then
            names[(name .. "-" .. realm):lower()] = true
            names[(name .. "-" .. realm:gsub("[%s%-]+", "")):lower()] = true
        end
    end
    return names
end

local function itemIDFromLink(link)
    if type(link) ~= "string" then return nil end
    return tonumber(link:match("item:(%d+)"))
end

-- ReadRow returns itemID, quantity, unit price, name, quality for one replicate row,
-- or nil plus a reason to skip it.
-- GetReplicateItemInfo returns: name, texture, count, quality, usable, level, levelType,
-- minBid, minIncrement, buyoutPrice, bidAmount, highBidder, bidderFullName, owner,
-- ownerFullName, saleStatus, itemID, hasAllInfo.
function A.ReadRow(index, own)
    local ah = C_AuctionHouse
    local ok, name, _, count, quality, _, _, _, _, _, buyout, _, _, _, owner, ownerFull, _, itemID =
        pcall(ah.GetReplicateItemInfo, index)
    if not ok then return nil, "error" end
    if type(itemID) ~= "number" or itemID <= 0 then
        if ah.GetReplicateItemLink then
            local okL, link = pcall(ah.GetReplicateItemLink, index)
            itemID = okL and itemIDFromLink(link) or nil
        end
    end
    if type(itemID) ~= "number" or itemID <= 0 then return nil, "no item" end
    if type(count) ~= "number" or count <= 0 then return nil, "no count" end
    if type(buyout) ~= "number" or buyout <= 0 then return nil, "bid only" end
    if (type(owner) == "string" and own[owner:lower()]) or (type(ownerFull) == "string" and own[ownerFull:lower()]) then
        return nil, "own"
    end
    return itemID, count, buyout / count, name, quality
end

-- ItemMeta returns { nm, ql, c, sc } for the item, so the website can show names.
-- The name comes from the scan row (in the client's language); class and subclass come
-- from GetItemInfoInstant, which needs no server round trip.
function A.ItemMeta(itemID, name, quality)
    local meta = {}
    if type(name) == "string" and name ~= "" then meta.nm = name end
    if type(quality) == "number" then meta.ql = quality end
    local getInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    if getInstant then
        local ok, _, _, _, _, _, classID, subClassID = pcall(getInstant, itemID)
        if ok and type(classID) == "number" then
            meta.c, meta.sc = classID, subClassID
        end
    end
    return meta
end

-- Aggregate turns { [itemID] = { [unitPrice] = qty } } into the saved item table:
-- { [itemID] = { p = lowest price, q = total qty, d = { {price, qty}, ... } } }.
-- Unit prices are rounded to whole copper; levels that round together are merged.
function A.Aggregate(raw, maxDepth)
    local items, count = {}, 0
    for itemID, byPrice in pairs(raw) do
        local merged, prices, total = {}, {}, 0
        for price, qty in pairs(byPrice) do
            local p = floor(price + 0.5)
            if p < 1 then p = 1 end
            if not merged[p] then
                merged[p] = 0
                prices[#prices + 1] = p
            end
            merged[p] = merged[p] + qty
            total = total + qty
        end
        if total > 0 then
            tsort(prices)
            local depth = {}
            for i = 1, #prices do
                if i > maxDepth then break end
                depth[i] = { prices[i], merged[prices[i]] }
            end
            items[itemID] = { p = prices[1], q = total, d = depth }
            count = count + 1
        end
    end
    return items, count
end

local function finish(scan)
    A.state.reading = false
    local s = settings()
    local items, count = A.Aggregate(scan.raw, s.maxDepth)
    for itemID, it in pairs(items) do
        local m = scan.meta[itemID]
        if m then it.nm, it.ql, it.c, it.sc = m.nm, m.ql, m.c, m.sc end
    end
    if scan.failed > scan.rows / 2 then
        say("扫描数据不完整（拍卖行可能在读取时被关闭了），这次没有保存。")
        return
    end
    if count == 0 then
        say("这次扫描没有可记录的一口价商品。")
        return
    end
    local snap = {
        v = 1,
        t = scan.t,
        mk = scan.market,
        fx = scan.faction,
        fxWhy = scan.factionWhy,
        ob = (UnitGUID and UnitGUID("player")) or "",
        src = "az",
        via = scan.via,
        rows = scan.rows,
        n = count,
        items = items,
    }
    A.Store(snap)
    if A.AfterScan then pcall(A.AfterScan, snap) end -- Market.lua: fresh prices for tooltips
    A.state.unsaved = (A.state.unsaved or 0) + 1 -- reaches disk on /reload or logout
    A.state.lastRows, A.state.lastAt = scan.rows, scan.t
    say(("已记录%s拍卖行 %s 种物品（%s 条挂单），已保存 %d 份扫描。/reload 后即可导入。"):format(
        FACTION_NAMES[scan.faction] or "", commas(count), commas(scan.rows), #A.db.snapshots))
    C_Timer.After(1, function() A.RequestNames() end)
end

------------------------------------------------------------------------
-- item names: a fresh client has not cached most items yet, so the scan returns them
-- without a name. Ask the game to load them, then write the names into saved scans.
------------------------------------------------------------------------

local function nameOf(id)
    local name, quality
    if C_Item and C_Item.GetItemNameByID then name = C_Item.GetItemNameByID(id) end
    if C_Item and C_Item.GetItemQualityByID then quality = C_Item.GetItemQualityByID(id) end
    if (not name or not quality) and GetItemInfo then
        local n, _, q = GetItemInfo(id)
        name, quality = name or n, quality or q
    end
    if type(name) ~= "string" or name == "" then name = nil end
    if type(quality) ~= "number" or quality < 0 then quality = nil end
    return name, quality
end

-- FillNames writes every name the client now knows into all saved scans.
-- Returns the set of item IDs still missing a name and how many were filled.
function A.FillNames()
    local db = A.db or A.InitDB()
    local missing, filled = {}, 0
    for _, snap in ipairs(db.snapshots) do
        for id, it in pairs(snap.items or {}) do
            if not it.nm or (it.ql or -1) < 0 then
                local name, quality = nameOf(id)
                if not it.nm then
                    if name then
                        it.nm, filled = name, filled + 1
                    else
                        missing[id] = true
                    end
                end
                if quality and (it.ql or -1) < 0 then it.ql = quality end
            end
        end
    end
    return missing, filled
end

-- RequestNames asks the game for every missing item, a few at a time, then fills in what
-- arrived. Quiet when nothing is missing. One run at a time.
function A.RequestNames(quiet)
    if A.state.naming then return 0 end
    local missing, filledNow = A.FillNames()
    local ids = {}
    for id in pairs(missing) do ids[#ids + 1] = id end
    if #ids == 0 then
        if filledNow > 0 and not quiet then say(("已补全 %s 个物品名称。"):format(commas(filledNow))) end
        A.CollectTooltips()
        return 0
    end
    A.state.naming = true
    local request = (C_Item and C_Item.RequestLoadItemDataByID) or function(id) if GetItemInfo then GetItemInfo(id) end end
    local i, round = 1, 1
    local function step()
        local stop = i + A.NAME_BATCH - 1
        if stop > #ids then stop = #ids end
        for j = i, stop do pcall(request, ids[j]) end
        i = stop + 1
        if i <= #ids then
            C_Timer.After(A.NAME_INTERVAL, step)
            return
        end
        C_Timer.After(A.NAME_SETTLE, function()
            local still, filledRound = A.FillNames()
            filledNow = filledNow + filledRound
            local left = 0
            for _ in pairs(still) do left = left + 1 end
            -- Answers can arrive late when many items are requested at once: ask again for
            -- the rest while the previous round still made progress.
            if left > 0 and filledRound > 0 and round < A.NAME_ROUNDS then
                round, ids, i = round + 1, {}, 1
                for id in pairs(still) do ids[#ids + 1] = id end
                step()
                return
            end
            A.state.naming = false
            A.CollectTooltips() -- items with a name are cached: their tooltips can be read now
            local filled = filledNow
            if filled > 0 and (A.state.unsaved or 0) == 0 then A.state.unsaved = 1 end -- new names reach disk on /reload
            if not quiet or filled > 0 then
                say(("补全物品名称：新增 %s 个%s。%s"):format(commas(filled),
                    left > 0 and ("，还有 " .. commas(left) .. " 个暂时取不到，下次登录会再试") or "",
                    filled > 0 and "/reload 后上传到网站。" or ""))
            end
            A.UpdateButton()
        end)
    end
    step()
    return #ids
end

------------------------------------------------------------------------
-- item tooltips: the lines the game shows on mouse-over (stats, requirements,
-- description), so the website can show the item the way the game does.
------------------------------------------------------------------------

local function hexColor(c, r, g, b)
    if c then
        if c.GetRGB then r, g, b = c:GetRGB() else r, g, b = c.r, c.g, c.b end
    end
    if type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then return nil end
    -- Red marks a requirement THIS character does not meet (level, class, already known):
    -- it depends on who scanned, so it is stored as plain white.
    if r > 0.9 and g < 0.2 and b < 0.2 then return nil end
    local hex = ("%02x%02x%02x"):format(floor(r * 255 + 0.5), floor(g * 255 + 0.5), floor(b * 255 + 0.5))
    if hex == "ffffff" then return nil end -- the default
    return hex
end

local function cleanText(t)
    if type(t) ~= "string" then return nil end
    t = t:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", ""):gsub("|A.-|a", "")
    t = t:gsub("^%s+", ""):gsub("%s+$", "")
    if t == "" then return nil end
    return t
end

local function addLine(out, l, lc, r, rc)
    l, r = cleanText(l), cleanText(r)
    if not l and not r then return end
    if #out >= A.TIP_MAX_LINES then return end
    out[#out + 1] = { l = l, lc = l and lc or nil, r = r, rc = r and rc or nil }
end

-- TooltipLines returns { { l=, lc=, r=, rc= }, ... } for the item, or nil while the client
-- has not loaded it. C_TooltipInfo where the client has it, else a hidden tooltip frame.
function A.TooltipLines(itemID)
    local out = {}
    if C_TooltipInfo and C_TooltipInfo.GetItemByID then
        local ok, data = pcall(C_TooltipInfo.GetItemByID, itemID)
        if not ok or type(data) ~= "table" or type(data.lines) ~= "table" then return nil end
        for _, ln in ipairs(data.lines) do
            addLine(out, ln.leftText, hexColor(ln.leftColor), ln.rightText, hexColor(ln.rightColor))
        end
    else
        local tip = A.scanTip
        if not tip then
            if not CreateFrame then return nil end
            tip = CreateFrame("GameTooltip", "AZDAQScanTip", nil, "GameTooltipTemplate")
            A.scanTip = tip
        end
        tip:SetOwner(WorldFrame or UIParent, "ANCHOR_NONE")
        tip:ClearLines()
        if not pcall(tip.SetItemByID, tip, itemID) then return nil end
        for i = 1, tip:NumLines() or 0 do
            local L, R = _G["AZDAQScanTipTextLeft" .. i], _G["AZDAQScanTipTextRight" .. i]
            local lt, rt = L and L:GetText(), R and R:IsShown() ~= false and R:GetText() or nil
            addLine(out, lt, L and hexColor(nil, L:GetTextColor()), rt, R and hexColor(nil, R:GetTextColor()))
        end
        tip:Hide()
    end
    local first = out[1] and out[1].l
    if not first or (RETRIEVING_ITEM_INFO and first == RETRIEVING_ITEM_INFO) then return nil end
    return out
end

-- CollectTooltips reads tooltips for every item in saved scans that has a name but no
-- tooltip yet, a few per frame so the game does not stutter. Items the client has not loaded
-- yet are requested from the server and tried again after a pause (like item names).
-- One run at a time.
function A.CollectTooltips()
    if A.state.tipping then return 0 end
    local db = A.db or A.InitDB()
    local ids, seen = {}, {}
    for _, snap in ipairs(db.snapshots) do
        for id, it in pairs(snap.items or {}) do
            local have = db.tooltips[id]
            if it.nm and not seen[id] and not (type(have) == "table" and have.v == A.TIP_VERSION) then
                seen[id] = true
                ids[#ids + 1] = id
            end
        end
    end
    if #ids == 0 then return 0 end
    A.state.tipping = true
    local request = (C_Item and C_Item.RequestLoadItemDataByID) or function(id) if GetItemInfo then GetItemInfo(id) end end
    local total = #ids
    local i, round, got, gotRound, retry = 1, 1, 0, 0, {}
    local step
    local function finishRound()
        if #retry > 0 and round < A.TIP_ROUNDS and (round == 1 or gotRound > 0) then
            -- the answers to this round's load requests arrive over the next seconds
            round, ids, i, gotRound, retry = round + 1, retry, 1, 0, {}
            C_Timer.After(A.NAME_SETTLE, step)
            return
        end
        A.state.tipping = false
        if got > 0 and (A.state.unsaved or 0) == 0 then A.state.unsaved = 1 end -- reaches disk on /reload
        A.UpdateButton()
    end
    step = function()
        local stop = i + A.TIP_BATCH - 1
        if stop > #ids then stop = #ids end
        for j = i, stop do
            local id = ids[j]
            local ok, lines = pcall(A.TooltipLines, id)
            if ok and lines then
                db.tooltips[id] = { v = A.TIP_VERSION, t = time(), lines = lines }
                got, gotRound = got + 1, gotRound + 1
            else
                pcall(request, id)
                retry[#retry + 1] = id
            end
        end
        i = stop + 1
        if i <= #ids then
            C_Timer.After(A.TIP_INTERVAL, step)
            return
        end
        finishRound()
    end
    step()
    return total
end

local function readSlice(scan)
    local ah = C_AuctionHouse
    local stop = scan.next + A.SLICE_ROWS * (A.SPEEDS[settings().speed] or 1) - 1
    if stop > scan.rows - 1 then stop = scan.rows - 1 end
    for i = scan.next, stop do
        local itemID, qty, unit, name, quality = A.ReadRow(i, scan.own)
        if itemID then
            if not scan.meta[itemID] or not scan.meta[itemID].nm then
                scan.meta[itemID] = A.ItemMeta(itemID, name, quality)
            end
            local bucket = scan.raw[itemID]
            if not bucket then
                bucket = {}
                scan.raw[itemID] = bucket
            end
            bucket[unit] = (bucket[unit] or 0) + qty
        elseif qty == "error" then
            scan.failed = scan.failed + 1
        end
    end
    scan.next = stop + 1
    A.state.progress = scan.next / scan.rows
    if scan.next < scan.rows then
        A.UpdateButton()
        C_Timer.After(0, function() readSlice(scan) end)
    else
        finish(scan)
        A.UpdateButton()
    end
end

-- StartRead reads the whole replicate buffer, unless it is the one we already saved.
function A.StartRead()
    local ah = C_AuctionHouse
    if A.state.reading or not ah or not ah.GetNumReplicateItems then return false end
    local rows = ah.GetNumReplicateItems() or 0
    if rows <= 0 then return false end
    local now = time()
    if A.state.lastRows == rows and A.state.lastAt and now - A.state.lastAt < A.REPEAT_GUARD then
        return false -- the same scan again (late item-info updates fire the event repeatedly)
    end
    local faction, why = A.state.ahFaction, A.state.ahFactionWhy
    if not faction then faction, why = A.DetectAuctionHouse() end
    if not faction then
        say("无法判断是哪个拍卖行，这次扫描没有保存。")
        return false
    end
    A.state.reading = true
    local scan = {
        t = now, rows = rows, next = 0, failed = 0, raw = {}, meta = {}, own = ownNames(),
        market = A.MarketKey(), faction = faction, factionWhy = why,
        via = A.state.selfScan and "azdaq" or "other addon",
    }
    A.state.selfScan = false
    A.state.waiting = false
    readSlice(scan)
    return true
end

-- OnReplicateUpdate waits until the buffer stops changing, then reads it once.
function A.OnReplicateUpdate()
    if A.state.quietTimer then A.state.quietTimer:Cancel() end
    A.state.quietTimer = C_Timer.NewTimer(A.QUIET_SEC, function()
        A.state.quietTimer = nil
        A.StartRead()
    end)
end

------------------------------------------------------------------------
-- events
------------------------------------------------------------------------

local handlers = {}
local frame = CreateFrame("Frame")

-- On adds a handler for a game event; the other files of the addon use it. Handlers for
-- the same event run in the order they were added.
function A.On(event, fn)
    local prev = handlers[event]
    handlers[event] = prev and function(...) prev(...); fn(...) end or fn
    frame:RegisterEvent(event)
end

function handlers.ADDON_LOADED(name)
    if name ~= ADDON_NAME then return end
    A.InitDB()
end

-- After login, fill in names missing from scans saved in earlier sessions. Delayed so
-- it does not compete with the loading screen.
function handlers.PLAYER_ENTERING_WORLD(isLogin, isReload)
    if A.state.backfilled then return end
    A.state.backfilled = true
    C_Timer.After(15, function() A.RequestNames(true) end)
end

function handlers.AUCTION_HOUSE_SHOW()
    A.state.ahOpen = true
    A.state.ahFaction, A.state.ahFactionWhy = A.DetectAuctionHouse()
    if A.EnsureButton() then
        A.UpdateButton()
        if C_Timer.NewTicker and not A.state.ticker then
            A.state.ticker = C_Timer.NewTicker(1, A.UpdateButton) -- cooldown countdown
        end
    end
end

function handlers.AUCTION_HOUSE_CLOSED()
    A.state.ahOpen = false
    A.state.waiting = false -- closing the window drops the scan the game was sending
    A.state.ahFaction, A.state.ahFactionWhy = nil, nil
    if A.state.ticker then
        A.state.ticker:Cancel()
        A.state.ticker = nil
    end
end

function handlers.REPLICATE_ITEM_LIST_UPDATE()
    A.OnReplicateUpdate()
end

A.handlers = handlers

for event in pairs(handlers) do
    frame:RegisterEvent(event)
end
frame:SetScript("OnEvent", function(_, event, ...)
    local h = handlers[event]
    if h then h(...) end
end)
A.frame = frame

------------------------------------------------------------------------
-- slash commands
------------------------------------------------------------------------

local HELP = {
    "/azdaq — 查看状态",
    "/azdaq config — 打开设置（也在 设置选项 → 插件 → 艾斯达克）",
    "/azdaq scan — 发起一次全量扫描（也可以点拍卖行窗口下方的“艾斯达克同步”按钮）",
    "/azdaq keep <数量> — 最多保存几份扫描（5–48，默认 24）",
    "/azdaq clear — 删除已保存的扫描",
    "/azdaq button reset — 把“艾斯达克同步”按钮放回默认位置（按住 Shift 可拖动按钮）",
    "安装 Auctionator 或 DungeonsForever 时，用它们扫描也会被自动记录。",
}

function A.Status()
    local db = A.db or A.InitDB()
    local n = #db.snapshots
    say(("v%s · 已保存 %d/%d 份扫描 · 市场 %s"):format(A.VERSION, n, db.settings.keep, A.MarketKey()))
    if n > 0 then
        local last = db.snapshots[n]
        local ago = floor((time() - (last.t or 0)) / 60)
        say(("最近一次：%s拍卖行，%s 种物品，%d 分钟前。"):format(FACTION_NAMES[last.fx] or "?", commas(last.n), ago))
    end
    if A.state.ahOpen then
        say(("当前拍卖行：%s（%s）"):format(FACTION_NAMES[A.state.ahFaction] or "未知", A.state.ahFactionWhy or ""))
    end
end

function A.Command(msg)
    local cmd, arg = (msg or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
    if cmd == "" or cmd == "status" then
        A.Status()
    elseif cmd == "scan" then
        A.RequestScan()
    elseif cmd == "config" or cmd == "options" or cmd == "设置" then
        if not (A.OpenOptions and A.OpenOptions()) then say("打不开设置界面，请从 设置选项 → 插件 里找“艾斯达克”。") end
    elseif cmd == "keep" then
        local n = tonumber(arg)
        if not n or n < 5 or n > 48 then
            say("用法：/azdaq keep 5–48")
        else
            local db = A.db or A.InitDB()
            db.settings.keep = floor(n)
            while #db.snapshots > db.settings.keep do tremove(db.snapshots, 1) end
            say(("最多保存 %d 份扫描。"):format(db.settings.keep))
        end
    elseif cmd == "button" and arg == "reset" then
        A.ResetButtonPosition()
        say("按钮已恢复到默认位置（拍卖行搜索栏左边，收藏星标旁）。")
    elseif cmd == "clear" then
        local db = A.db or A.InitDB()
        db.snapshots = {}
        A.state.lastRows, A.state.lastAt = nil, nil
        say("已删除所有保存的扫描。")
    else
        for _, line in ipairs(HELP) do say(line) end
    end
end

------------------------------------------------------------------------
-- "艾斯达克同步" button on the auction house window
------------------------------------------------------------------------

local function fmtLeft(sec)
    sec = floor(sec)
    return ("%d:%02d"):format(floor(sec / 60), sec % 60)
end

-- CooldownLeft estimates the game's full-scan cooldown from the last scan we started or
-- saw finish (by any addon). It can only underestimate, never block a scan the game allows
-- after a /reload, because the state starts empty then.
function A.CooldownLeft()
    local last = A.state.requestedAt or 0
    if (A.state.lastAt or 0) > last then last = A.state.lastAt end
    if last == 0 then return 0 end
    local left = A.COOLDOWN - (time() - last)
    return left > 0 and left or 0
end

-- RequestScan starts a full scan (button or /azdaq scan).
function A.RequestScan()
    local ah = C_AuctionHouse
    if not A.state.ahOpen then
        say("请先打开拍卖行。")
    elseif A.state.reading then
        say("正在读取上一次扫描，请稍候。")
    elseif not (ah and ah.ReplicateItems) then
        say("这个游戏版本不支持全量扫描。")
    elseif A.CooldownLeft() > 0 then
        say(("游戏限制约 15 分钟只能全量扫描一次，还要等 %s。"):format(fmtLeft(A.CooldownLeft())))
    else
        A.state.selfScan = true
        A.state.requestedAt = time()
        local ok = pcall(ah.ReplicateItems)
        if ok then (A.db or A.InitDB()).lastRequest = time() end -- survives /reload, for auto scan
        A.state.waiting = ok
        say(ok and "已发起全量扫描，游戏正在传送数据。等按钮变成“重载以上传”再 reload。" or "发起扫描失败。")
        A.UpdateButton()
        return ok
    end
    return false
end

-- ButtonState returns state, label, enabled.
function A.ButtonState()
    if A.state.reading then
        return "reading", ("读取中 %d%%"):format(floor((A.state.progress or 0) * 100)), false
    end
    -- Between our request and the data arriving the game is still sending ~500,000 rows.
    -- Showing the cooldown here looked like "done"; a /reload now would lose the scan.
    if A.state.waiting and time() - (A.state.requestedAt or 0) < A.WAIT_MAX then
        return "waiting", "等待数据…", false
    end
    local left = A.CooldownLeft()
    if (A.state.unsaved or 0) > 0 and left > 0 then
        return "reload", "重载以上传", true
    end
    if left > 0 then
        return "cooldown", "冷却 " .. fmtLeft(left), false
    end
    return "ready", "艾斯达克同步", true
end

function A.UpdateButton()
    local b = A.button
    if not b then return end
    local state, label, enabled = A.ButtonState()
    b.azState = state
    b:SetText(label)
    if enabled then b:Enable() else b:Disable() end
end

local function onClick(self)
    if self.azState == "reload" then
        -- Allowed because the player clicked: writes AZDAQ.lua so the uploader can send it.
        if ReloadUI then ReloadUI() end
    elseif self.azState == "ready" then
        A.RequestScan()
    end
end

local function onEnter(self)
    local tip = GameTooltip
    if not tip then return end
    tip:SetOwner(self, "ANCHOR_TOP")
    tip:SetText("艾斯达克 AZDAQ")
    tip:AddLine("扫描整个拍卖行并记录物价（只记价格，不记卖家）。", 1, 1, 1, true)
    tip:AddLine("顺序：等待数据 → 读取中 → 重载以上传。读取完成前不要 /reload，否则这次扫描作废。", 0.8, 0.8, 0.8, true)
    tip:AddLine("记录完成后点“重载以上传”，自动上传程序会把数据传到网站。", 0.8, 0.8, 0.8, true)
    tip:AddLine("游戏限制：约 15 分钟只能全量扫描一次（所有插件共用）。", 0.8, 0.8, 0.8, true)
    tip:AddLine("按住 Shift 拖动可以移动按钮；/azdaq button reset 恢复默认位置。", 0.6, 0.6, 0.6, true)
    local db = A.db or A.InitDB()
    tip:AddLine(("已保存 %d 份扫描，本次登录新增 %d 份"):format(#db.snapshots, A.state.unsaved or 0), 0.89, 0.71, 0.35)
    tip:Show()
end

-- placeButton puts the button where the player last dragged it, or by default inside the
-- window, in the empty space of the search row just left of the favorites (star) button.
-- Outside the window is avoided: other addons dock panels there (DungeonsForever on the
-- right, Auctionator's tabs along the bottom).
local function placeButton(b, parent)
    local pos = (A.db or A.InitDB()).settings.button
    b:ClearAllPoints()
    if type(pos) == "table" and type(pos.x) == "number" and type(pos.y) == "number" then
        b:SetPoint("TOPLEFT", parent, "TOPLEFT", pos.x, pos.y)
        return
    end
    local bar = parent.SearchBar
    local anchor = bar and (bar.FavoritesSearchButton or bar.SearchBox)
    if anchor then
        b:SetPoint("RIGHT", anchor, "LEFT", -10, 0)
    else
        b:SetPoint("TOPLEFT", parent, "TOPLEFT", 140, -32) -- older layouts without a search bar
    end
end

function A.ResetButtonPosition()
    (A.db or A.InitDB()).settings.button = nil
    if A.button then placeButton(A.button, AuctionHouseFrame or AuctionFrame) end
end

-- savePosition stores the dragged position relative to the window's top-left corner.
local function savePosition(b, parent)
    local l, t, pl, pt = b:GetLeft(), b:GetTop(), parent:GetLeft(), parent:GetTop()
    if l and t and pl and pt then
        (A.db or A.InitDB()).settings.button = { x = floor(l - pl + 0.5), y = floor(t - pt + 0.5) }
    end
    placeButton(b, parent)
end

-- EnsureButton creates the button once. It draws above the window's other controls and
-- can be moved with Shift + drag (the position is saved).
function A.EnsureButton()
    if A.button then return A.button end
    local parent = AuctionHouseFrame or AuctionFrame
    if not parent or not CreateFrame then return nil end
    local b = CreateFrame("Button", "AZDAQSyncButton", parent, "UIPanelButtonTemplate")
    b:SetSize(136, 24)
    if b.SetFrameStrata then b:SetFrameStrata("HIGH") end -- above other addons' docked panels
    if parent.GetFrameLevel and b.SetFrameLevel then b:SetFrameLevel(parent:GetFrameLevel() + 20) end
    placeButton(b, parent)
    b:SetMovable(true)
    b:SetClampedToScreen(true)
    b:RegisterForDrag("LeftButton")
    b:SetScript("OnDragStart", function(self) if IsShiftKeyDown and IsShiftKeyDown() then self:StartMoving() end end)
    b:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); savePosition(self, parent) end)
    b:SetScript("OnClick", onClick)
    b:SetScript("OnEnter", onEnter)
    b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    A.button = b
    return b
end

SLASH_AZDAQ1 = "/azdaq"
SlashCmdList = SlashCmdList or {}
SlashCmdList.AZDAQ = A.Command
