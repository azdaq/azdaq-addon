-- AZDAQ: prices on mouse-over, the "sells better to a merchant" hint, auto scan and the
-- Auctionator price fill. Everything here only reads what Core.lua recorded and what the
-- 艾斯达克同步 program put into Data.lua; nothing is bought, sold or posted.
--
-- Written for the WoW Lua 5.1 runtime (no goto, no //, no bit operators).

local _, ns = ...
local A = ns.AZDAQ

local floor = math.floor

A.DAYS = 7           -- days of history in Data.lua
A.FRESH_SEC = 172800 -- a price older than 2 days is shown with its age
A.LOW_SHARE = 0.15   -- 低价区均价: mean of the cheapest 15% of the units on sale
A.FILL_BATCH = 400   -- Auctionator prices written per frame
A.AUTO_DELAY = 1.5   -- seconds after the auction house opens before an auto scan starts

------------------------------------------------------------------------
-- prices: the website's history (Data.lua) plus your own latest scan
------------------------------------------------------------------------

local function num(s)
    if s == nil or s == "" then return nil end
    return tonumber(s)
end

-- ParseEntry turns "min,ref,qty,prev|d1,...,d7" into a table; nil when it is not that.
function A.ParseEntry(s)
    if type(s) ~= "string" then return nil end
    local head, tail = s:match("^([%d,]*)|([%d,]*)$")
    if not head then return nil end
    local min, ref, qty, prev = head:match("^(%d*),(%d*),(%d*),(%d*)$")
    if not min then return nil end
    local days, i = {}, 0
    for v in (tail .. ","):gmatch("(%d*),") do
        i = i + 1
        days[i] = num(v) -- a gap stays nil; use A.DAYS, not #days
    end
    if i ~= A.DAYS then return nil end
    return { min = num(min), ref = num(ref), qty = num(qty), prev = num(prev), days = days }
end

-- Where returns the market and auction house whose prices apply right now: the auction
-- house that is open, else the one of your faction.
function A.Where()
    local faction = (A.state.ahOpen and A.state.ahFaction) or A.PlayerFaction()
    return A.MarketKey(), faction
end

-- SiteData returns the website's table for one market + faction, or nil.
function A.SiteData(market, faction)
    local d = AZDAQ_DATA
    if type(d) ~= "table" or d.v ~= 1 or type(d.markets) ~= "table" then return nil end
    local m = d.markets[market]
    local f = type(m) == "table" and m[faction] or nil
    if type(f) ~= "table" or type(f.items) ~= "table" then return nil end
    return f
end

-- LatestScan returns your newest saved scan of one market + faction, or nil.
function A.LatestScan(market, faction)
    local snaps = (A.db or A.InitDB()).snapshots
    for i = #snaps, 1, -1 do
        local s = snaps[i]
        if s.mk == market and s.fx == faction then return s end
    end
    return nil
end

-- LowAvg is the mean unit price of the cheapest share of the supply, from the saved depth
-- (cheapest levels first). With little depth it is simply the cheapest price.
function A.LowAvg(depth, total)
    if type(depth) ~= "table" or #depth == 0 then return nil end
    local want = (total or 0) * A.LOW_SHARE
    if want < 1 then want = 1 end
    local got, sum = 0, 0
    for _, lv in ipairs(depth) do
        local take = lv[2]
        if got + take > want then take = want - got end
        sum, got = sum + lv[1] * take, got + take
        if got >= want then break end
    end
    if got <= 0 then return nil end
    return floor(sum / got + 0.5)
end

-- Quote collects what is known about one item:
--   min, low, qty  the current lowest price, low-range average and quantity on sale
--   t              when those were seen
--   own            true when they come from your own scan (newer than the website's data)
--   ref, prev      the website's price now and 24 hours ago (for the change)
--   days           7 daily prices from the website, oldest first, gaps are nil
-- It returns nil when nothing is known.
function A.Quote(itemID, market, faction)
    if not market then market, faction = A.Where() end
    if not faction then return nil end
    local q
    local site = A.SiteData(market, faction)
    local e = site and A.ParseEntry(site.items[itemID])
    if e then
        q = { ref = e.ref, prev = e.prev, days = e.days }
        if e.min then q.min, q.low, q.qty, q.t = e.min, e.ref, e.qty, site.t end
    end
    local scan = A.LatestScan(market, faction)
    local it = scan and scan.items and scan.items[itemID]
    if it and it.p and (not q or not q.t or (scan.t or 0) > (q.t or 0)) then
        q = q or {}
        q.min, q.qty, q.t, q.own = it.p, it.q, scan.t, true
        q.low = A.LowAvg(it.d, it.q) or it.p
    end
    return q
end

-- Change returns the 24-hour change in percent, or nil.
function A.Change(q)
    if not q or not q.ref or not q.prev or q.prev <= 0 then return nil end
    return (q.ref - q.prev) / q.prev * 100
end

------------------------------------------------------------------------
-- text helpers
------------------------------------------------------------------------

local GOLD = "|cffe2b558"

function A.Money(copper)
    copper = floor((copper or 0) + 0.5)
    local coins = (C_CurrencyInfo and C_CurrencyInfo.GetCoinTextureString) or GetCoinTextureString
    if coins then
        local ok, text = pcall(coins, copper)
        if ok and type(text) == "string" then return text end
    end
    local g, s, c = floor(copper / 10000), floor(copper / 100) % 100, copper % 100
    local out = ""
    if g > 0 then out = out .. "|cffffd100" .. g .. "金|r" end
    if s > 0 or g > 0 then out = out .. "|cffc7c7cf" .. s .. "银|r" end
    return out .. "|cffeda55f" .. c .. "铜|r"
end

-- Spark draws the daily prices as small bars inside one line of text: no extra frame is
-- needed, so it works in every tooltip. A day without data is a thin grey mark.
A.SPARK_H, A.SPARK_W = 12, 5
function A.Spark(days)
    local lo, hi
    for i = 1, A.DAYS do
        local v = days[i]
        if v then
            if not lo or v < lo then lo = v end
            if not hi or v > hi then hi = v end
        end
    end
    if not lo then return nil end
    local out = {}
    for i = 1, A.DAYS do
        local v = days[i]
        local h, r, g, b = 1, 110, 110, 110
        if v then
            h = (hi > lo) and (3 + floor((v - lo) / (hi - lo) * (A.SPARK_H - 3) + 0.5)) or floor(A.SPARK_H / 2)
            r, g, b = 226, 181, 88
            if i == A.DAYS then r, g, b = 255, 236, 170 end -- today
        end
        -- |Tfile:height:width:x:y:fileW:fileH:left:right:top:bottom:r:g:b|t
        -- y lowers shorter bars so that all bars stand on one baseline.
        out[i] = ("|TInterface\\Buttons\\WHITE8X8:%d:%d:0:%d:8:8:0:8:0:8:%d:%d:%d|t"):format(
            h, A.SPARK_W, -floor((A.SPARK_H - h) / 2), r, g, b)
    end
    return table.concat(out, " ")
end

local function age(t)
    local sec = time() - (t or 0)
    if sec < 5400 then return floor(sec / 60 + 0.5) .. " 分钟前" end
    if sec < 172800 then return floor(sec / 3600 + 0.5) .. " 小时前" end
    return floor(sec / 86400 + 0.5) .. " 天前"
end
A.Age = age

local function vendorPrice(itemID)
    local info = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if not info then return nil end
    local ok, _, _, _, _, _, _, _, _, _, _, price = pcall(info, itemID)
    if ok and type(price) == "number" and price > 0 then return price end
    return nil
end
A.VendorPrice = vendorPrice

------------------------------------------------------------------------
-- mouse-over lines
------------------------------------------------------------------------

-- TooltipLines returns the lines to add for an item: { {left, right}, ... }, the first
-- one being the header. Empty when nothing is known or everything is switched off.
function A.PriceLines(itemID)
    local s = A.Settings()
    local q = A.Quote(itemID)
    local lines = {}
    local function add(l, r) lines[#lines + 1] = { l, r } end
    if q and q.min then
        if s.tipMin then add("拍卖最低价", A.Money(q.min)) end
        if s.tipLowAvg and q.low then add("低价区均价", A.Money(q.low)) end
        if s.tipQty and q.qty then add("在售量", tostring(q.qty)) end
    end
    if s.tipVendor then
        local v = vendorPrice(itemID)
        if v then add("卖店单价", A.Money(v)) end
    end
    if q and s.tipChange then
        local c = A.Change(q)
        if c then
            -- red = up, green = down, as on the website
            local color = (c > 0.05 and "|cffff5555") or (c < -0.05 and "|cff55dd55") or "|cffbbbbbb"
            add("24 小时涨幅", ("%s%+.1f%%|r"):format(color, c))
        end
    end
    if q and s.tipTrend and q.days then
        local spark = A.Spark(q.days)
        if spark then add("7 天走势", spark) end
    end
    if #lines == 0 then return lines end
    local note = ""
    if q and q.t then
        note = (q.own and "你的扫描 · " or "") .. age(q.t)
    end
    table.insert(lines, 1, { GOLD .. "艾斯达克|r", "|cff888888" .. note .. "|r" })
    return lines
end

local done = setmetatable({}, { __mode = "k" }) -- tooltips that already carry our lines

function A.AddPriceLines(tip, itemID)
    if not tip or type(itemID) ~= "number" or done[tip] == itemID then return end
    if not tip.AddDoubleLine then return end
    local lines = A.PriceLines(itemID)
    if #lines == 0 then return end
    done[tip] = itemID
    for _, ln in ipairs(lines) do
        tip:AddDoubleLine(ln[1], ln[2], 0.85, 0.85, 0.85, 1, 1, 1)
    end
    if tip.Show then tip:Show() end -- lets the tooltip grow to fit the new lines
end

local function itemIDOf(tip, data)
    if type(data) == "table" and type(data.id) == "number" then return data.id end
    if tip and tip.GetItem then
        local ok, _, link = pcall(tip.GetItem, tip)
        if ok and type(link) == "string" then return tonumber(link:match("item:(%d+)")) end
    end
    return nil
end

-- HookTooltips adds our lines to item tooltips. Newer clients have TooltipDataProcessor,
-- older ones the OnTooltipSetItem script; both are tried, the "done" table avoids doubles.
function A.HookTooltips()
    if A.state.tipsHooked then return end
    A.state.tipsHooked = true
    local function onItem(tip, data)
        local ok, id = pcall(itemIDOf, tip, data)
        if ok and id then pcall(A.AddPriceLines, tip, id) end
    end
    if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
        pcall(TooltipDataProcessor.AddTooltipPostCall, Enum.TooltipDataType.Item, onItem)
    end
    for _, name in ipairs({ "GameTooltip", "ItemRefTooltip" }) do
        local tip = _G[name]
        if type(tip) == "table" and tip.HookScript then
            pcall(tip.HookScript, tip, "OnTooltipSetItem", onItem)
            pcall(tip.HookScript, tip, "OnTooltipCleared", function(self) done[self] = nil end)
        end
    end
end

------------------------------------------------------------------------
-- merchant: which bag items sell better here than at the auction house
------------------------------------------------------------------------

local function bagSlot(bag, slot)
    local C = C_Container
    if C and C.GetContainerItemInfo then
        local info = C.GetContainerItemInfo(bag, slot)
        if type(info) ~= "table" then return nil end
        return info.itemID, info.stackCount or 1, info.hasNoValue, info.isBound
    end
    if GetContainerItemInfo then
        local _, count, _, _, _, _, link, _, noValue, id = GetContainerItemInfo(bag, slot)
        if not id and type(link) == "string" then id = tonumber(link:match("item:(%d+)")) end
        return id, count or 1, noValue, nil
    end
    return nil
end

-- VendorPicks lists bag items whose merchant price is at least vendorPct% of the lowest
-- auction price: { { id=, count=, vendor=, ah= }, ... }, most gold first. Soulbound items
-- are left out (they cannot be auctioned, so there is nothing to compare).
function A.VendorPicks()
    local pct = A.Settings().vendorPct
    local slots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local byID, picks = {}, {}
    if not slots then return picks end
    for bag = 0, 4 do
        for slot = 1, slots(bag) or 0 do
            local id, count, noValue, bound = bagSlot(bag, slot)
            if id and not noValue and not bound then
                byID[id] = (byID[id] or 0) + (count or 1)
            end
        end
    end
    for id, count in pairs(byID) do
        local v = vendorPrice(id)
        local q = v and A.Quote(id)
        if q and q.min and v >= q.min * pct / 100 then
            picks[#picks + 1] = { id = id, count = count, vendor = v, ah = q.min }
        end
    end
    table.sort(picks, function(a, b)
        local x, y = a.vendor * a.count, b.vendor * b.count
        if x ~= y then return x > y end
        return a.id < b.id
    end)
    return picks
end

local function itemName(id)
    local name
    if C_Item and C_Item.GetItemNameByID then name = C_Item.GetItemNameByID(id) end
    if not name and GetItemInfo then name = GetItemInfo(id) end
    return (type(name) == "string" and name ~= "") and name or ("物品 " .. id)
end

local function vendorTip(self)
    local tip = GameTooltip
    if not tip then return end
    tip:SetOwner(self, "ANCHOR_RIGHT")
    tip:SetText("艾斯达克 · 推荐卖店")
    local picks = A.state.picks or {}
    if #picks == 0 then
        tip:AddLine("背包里没有卖给商人更划算的物品。", 1, 1, 1, true)
    else
        tip:AddLine(("卖店价不低于拍卖行最低价的 %d%% 的物品（只提示，不会自动出售）："):format(A.Settings().vendorPct), 0.8, 0.8, 0.8, true)
        for i, p in ipairs(picks) do
            if i > 12 then
                tip:AddLine(("……还有 %d 种"):format(#picks - 12), 0.6, 0.6, 0.6)
                break
            end
            tip:AddDoubleLine(("%s ×%d"):format(itemName(p.id), p.count),
                ("卖店 %s · 拍卖 %s"):format(A.Money(p.vendor), A.Money(p.ah)), 1, 1, 1, 0.8, 0.8, 0.8)
        end
    end
    tip:Show()
end

-- UpdateVendorButton shows "推荐卖店 (n)" on the merchant window; it blinks while n > 0.
function A.UpdateVendorButton()
    local b = A.vendorButton
    if not b then
        local parent = MerchantFrame
        if not parent or not CreateFrame then return nil end
        b = CreateFrame("Button", "AZDAQVendorButton", parent, "UIPanelButtonTemplate")
        b:SetSize(120, 22)
        b:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -34, -30)
        if b.SetFrameStrata then b:SetFrameStrata("HIGH") end
        b:SetScript("OnEnter", vendorTip)
        b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
        b:SetScript("OnClick", vendorTip)
        A.vendorButton = b
    end
    local picks = A.Settings().vendorHint and A.VendorPicks() or {}
    A.state.picks = picks
    if A.state.blink then
        A.state.blink:Cancel()
        A.state.blink = nil
    end
    if b.SetAlpha then b:SetAlpha(1) end
    if not A.Settings().vendorHint then
        b:Hide()
        return b
    end
    b:SetText(#picks > 0 and ("推荐卖店 (%d)"):format(#picks) or "推荐卖店")
    b:Show()
    if #picks > 0 and C_Timer.NewTicker and b.SetAlpha then
        local on = true
        A.state.blink = C_Timer.NewTicker(0.6, function()
            on = not on
            b:SetAlpha(on and 1 or 0.45)
        end)
    end
    return b
end

A.On("MERCHANT_SHOW", function()
    A.state.merchantOpen = true
    pcall(A.UpdateVendorButton)
end)

A.On("MERCHANT_CLOSED", function()
    A.state.merchantOpen = false
    if A.state.blink then
        A.state.blink:Cancel()
        A.state.blink = nil
    end
end)

A.On("BAG_UPDATE_DELAYED", function()
    if A.state.merchantOpen then pcall(A.UpdateVendorButton) end
end)

------------------------------------------------------------------------
-- after a scan: Auctionator price fill
------------------------------------------------------------------------

-- FillAuctionator writes a scan's lowest prices into Auctionator's own price list, so
-- addons that read prices from Auctionator see them too. Only for our own scan of a
-- faction auction house: Auctionator keeps one list per faction and has none for the
-- neutral one, and its own scans need no help. Returns how many prices it will write.
function A.FillAuctionator(snap)
    local db = Auctionator and Auctionator.Database
    if type(db) ~= "table" or type(db.SetPrice) ~= "function" then return 0 end
    if type(snap) ~= "table" or snap.fx == "N" or snap.fx ~= A.PlayerFaction() then return 0 end
    local ids = {}
    for id, it in pairs(snap.items or {}) do
        if it.p then ids[#ids + 1] = id end
    end
    local i = 1
    local function step()
        local stop = i + A.FILL_BATCH - 1
        if stop > #ids then stop = #ids end
        for j = i, stop do
            local it = snap.items[ids[j]]
            pcall(db.SetPrice, db, tostring(ids[j]), it.p, it.q)
        end
        i = stop + 1
        if i <= #ids then C_Timer.After(0, step) end
    end
    if #ids > 0 then step() end
    return #ids
end

function A.AfterScan(snap)
    if A.Settings().fillAuctionator and snap.via == "azdaq" then
        local n = A.FillAuctionator(snap)
        if n > 0 then A.Say(("已把 %d 个价格写入 Auctionator。"):format(n)) end
    end
    if A.state.merchantOpen then pcall(A.UpdateVendorButton) end
end

------------------------------------------------------------------------
-- auto scan (off unless the player turns it on)
------------------------------------------------------------------------

-- AutoScan starts a full scan shortly after the auction house opens, at most once per
-- game cooldown. The time of our last request is saved, so a /reload does not make it
-- ask again while the game would refuse anyway.
function A.AutoScan()
    if not A.Settings().autoScan or not A.state.ahOpen or A.state.reading or A.state.waiting then return false end
    local last = (A.db or A.InitDB()).lastRequest or 0
    if time() - last < A.COOLDOWN or A.CooldownLeft() > 0 then return false end
    return A.RequestScan() == true
end

A.On("AUCTION_HOUSE_SHOW", function()
    if A.Settings().autoScan then
        C_Timer.After(A.AUTO_DELAY, function() A.AutoScan() end)
    end
end)

------------------------------------------------------------------------
-- start-up
------------------------------------------------------------------------

A.On("PLAYER_ENTERING_WORLD", function()
    -- Remember which market and faction this character plays in: the 艾斯达克同步 program
    -- reads it from the saved file to know which price history to download.
    local db = A.db or A.InitDB()
    local faction = A.PlayerFaction()
    if faction then db.me = { mk = A.MarketKey(), fx = faction } end
    A.HookTooltips()
end)

-- DataStatus describes the loaded history in one line, for the settings page and /azdaq.
function A.DataStatus()
    local market, faction = A.MarketKey(), A.PlayerFaction()
    local site = faction and A.SiteData(market, faction)
    if not site then
        return false, "未加载历史数据。装上“艾斯达克同步”程序后会自动下载，/reload 生效。"
    end
    local day = date and date("%Y-%m-%d %H:%M", site.t or 0) or tostring(site.t)
    return true, ("已加载历史数据：%s（%s，%s 件物品）"):format(
        ({ A = "联盟", H = "部落", N = "中立" })[faction] or "?", day, tostring(site.n or "?"))
end
