-- Tests for the AZDAQ addon against a mocked WoW API.
--   lua addon/tests/run.lua [path/to/write/AZDAQ.lua]
-- With a path, the resulting AZDAQ_DB is written in SavedVariables format for azdaq-import.

local here = arg[0]:match("^(.*)/[^/]*$") or "."
local addonFile = here .. "/../AZDAQ/Core.lua"

local failures, passed = 0, 0
local function check(cond, msg)
    if cond then passed = passed + 1 else failures = failures + 1; print("FAIL: " .. msg) end
end

------------------------------------------------------------------------
-- mocked WoW environment
------------------------------------------------------------------------

local clock = 1796112000 -- 2026-12-01 08:00 UTC
local timers = {}
local chat = {}
local frames = {}

local function resetEnv(opts)
    opts = opts or {}
    timers, chat, frames = {}, {}, {}
    _G.AZDAQ_DB = opts.db
    _G.DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) chat[#chat + 1] = m end }
    _G.time = function() return clock end
    _G.GetCurrentRegion = function() return 5 end
    _G.GetRealmName = function() return "Thunder Bluff" end
    _G.UnitFullName = function() return "Thrall", "ThunderBluff" end
    _G.UnitName = function() return "Thrall" end
    _G.Enum = { GameRule = { PvPRuleset = 1, RPRuleset = 2, HardcoreRuleset = 3 } }
    _G.C_GameRules = { IsGameRuleActive = function(id) return id == 1 end }
    _G.npcFaction, _G.npcGUID = opts.npcFaction, opts.npcGUID
    _G.UnitFactionGroup = function(u)
        if u == "player" then return "Horde" end
        if u == "npc" then return _G.npcFaction end
    end
    _G.UnitGUID = function(u)
        if u == "player" then return "Player-4395-0A1B2C3D" end
        if u == "npc" then return _G.npcGUID end
    end
    _G.C_Timer = {
        After = function(_, fn) timers[#timers + 1] = { fn = fn } end,
        NewTimer = function(_, fn)
            local t = { fn = fn }
            function t:Cancel() self.cancelled = true end
            timers[#timers + 1] = t
            return t
        end,
        -- repeating tickers are not run by runTimers; tests call _G.lastTicker.fn() by hand
        NewTicker = function(_, fn)
            local t = { fn = fn }
            function t:Cancel() self.cancelled = true end
            _G.lastTicker = t
            return t
        end,
    }
    _G.CreateFrame = function(kind, name, parent, template)
        local f = { events = {}, scripts = {}, kind = kind, name = name, parent = parent, template = template, enabled = true }
        function f:RegisterEvent(e) self.events[e] = true end
        function f:SetScript(what, fn)
            self.scripts[what] = fn
            if what == "OnEvent" then self.onEvent = fn end
        end
        function f:SetSize(w, h) self.w, self.h = w, h end
        function f:SetPoint(...) self.point = { ... } end
        function f:SetText(t) self.text = t end
        function f:GetText() return self.text end
        function f:Enable() self.enabled = true end
        function f:Disable() self.enabled = false end
        function f:Click() if self.enabled and self.scripts.OnClick then self.scripts.OnClick(self) end end
        function f:ClearAllPoints() self.point = nil end
        function f:SetFrameLevel(l) self.level = l end
        function f:SetFrameStrata(st) self.strata = st end
        function f:SetMovable(m) self.movable = m end
        function f:SetClampedToScreen() end
        function f:RegisterForDrag(btn) self.dragButton = btn end
        function f:StartMoving() self.moving = true end
        function f:StopMovingOrSizing() self.moving = false end
        function f:GetLeft() return self.left end
        function f:GetTop() return self.top end
        if kind == "GameTooltip" then -- the hidden scanning tooltip (fallback without C_TooltipInfo)
            function f:SetOwner() end
            function f:Hide() end
            function f:ClearLines() self.n = 0 end
            function f:NumLines() return self.n or 0 end
            function f:SetItemByID(id)
                local data = _G.tips[id]
                self.n = data and #data.lines or 0
                local function region(text, c)
                    return { GetText = function() return text end, IsShown = function() return text ~= nil end,
                        GetTextColor = function() if c then return c.r, c.g, c.b end return 1, 1, 1 end }
                end
                for i, ln in ipairs(data and data.lines or {}) do
                    _G[name .. "TextLeft" .. i] = region(ln.leftText, ln.leftColor)
                    _G[name .. "TextRight" .. i] = region(ln.rightText, ln.rightColor)
                end
            end
        end
        frames[#frames + 1] = f
        return f
    end
    _G.AuctionHouseFrame = nil
    if not opts.noAHFrame then
        _G.AuctionHouseFrame = { name = "AuctionHouseFrame", GetFrameLevel = function() return 5 end,
            GetLeft = function() return 100 end, GetTop = function() return 700 end,
            SearchBar = { FavoritesSearchButton = { name = "Star" } } }
        if opts.noSearchBar then _G.AuctionHouseFrame.SearchBar = nil end
    end
    _G.shiftDown = false
    _G.IsShiftKeyDown = function() return _G.shiftDown end
    _G.reloads = 0
    _G.ReloadUI = function() _G.reloads = _G.reloads + 1 end
    _G.tooltipLines = {}
    _G.GameTooltip = {
        SetOwner = function() end, Hide = function() end, Show = function() end,
        SetText = function(_, t) _G.tooltipLines = { t } end,
        AddLine = function(_, t) _G.tooltipLines[#_G.tooltipLines + 1] = t end,
    }
    _G.SlashCmdList = {}
    _G.tips = opts.tips or {}
    _G.C_TooltipInfo = { GetItemByID = function(id) return _G.tips[id] end }
    _G.BreakUpLargeNumbers = nil
    -- the replicate buffer: rows of {itemID, count, buyout, owner, link}
    _G.rows = opts.rows or {}
    _G.replicateCalls = 0
    _G.C_AuctionHouse = {
        GetNumReplicateItems = function() return #_G.rows end,
        GetReplicateItemInfo = function(i)
            local r = _G.rows[i + 1] -- the game's index is 0-based
            if not r then error("bad index") end
            if r.broken then error("item info failed") end
            return r.name, 1, r[2], r.q or 1, true, 1, "", 0, 0, r[3], 0, false, nil, r[4], r[5], 0, r[1], true
        end,
        GetReplicateItemLink = function(i) local r = _G.rows[i + 1]; return r and r.link end,
        ReplicateItems = function() _G.replicateCalls = _G.replicateCalls + 1 end,
    }
    -- item info: _G.knownNames is what the client has cached; requesting an item in
    -- _G.serverNames "loads" it (the game answers asynchronously in reality).
    _G.knownNames, _G.serverNames, _G.requested = opts.knownNames or {}, opts.serverNames or {}, {}
    _G.C_Item = {
        GetItemInfoInstant = function(id)
            local cls = ({ [14047] = { 7, 5 }, [13468] = { 7, 9 }, [7078] = { 7, 10 }, [4338] = { 7, 5 } })[id]
            if not cls then return nil end
            return id, "Trade Goods", "x", "", 1, cls[1], cls[2]
        end,
        GetItemNameByID = function(id) return _G.knownNames[id] and _G.knownNames[id][1] end,
        GetItemQualityByID = function(id) return _G.knownNames[id] and _G.knownNames[id][2] end,
        RequestLoadItemDataByID = function(id)
            _G.requested[#_G.requested + 1] = id
            -- _G.slowNames answer only on the second request (a late reply in the real game)
            if _G.slowNames and _G.slowNames[id] then
                _G.slowSeen = _G.slowSeen or {}
                if _G.slowSeen[id] then _G.knownNames[id] = _G.slowNames[id] else _G.slowSeen[id] = true end
                return
            end
            if _G.serverNames[id] then _G.knownNames[id] = _G.serverNames[id] end
            if _G.serverTips and _G.serverTips[id] then _G.tips[id] = _G.serverTips[id] end -- tooltip data loads too
        end,
    }
end

local function load()
    local chunk = assert(loadfile(addonFile))
    local ns = {}
    chunk("AZDAQ", ns)
    return ns.AZDAQ, frames[1]
end

local function fire(f, event, ...) f.onEvent(f, event, ...) end

-- runTimers runs queued timers (and the ones they queue) like the game's frame loop.
local function runTimers()
    local n = 0
    while #timers > 0 do
        local t = table.remove(timers, 1)
        if not t.cancelled then t.fn() end
        n = n + 1
        assert(n < 10000, "timer loop")
    end
end

local function lastChat() return chat[#chat] or "" end

------------------------------------------------------------------------
-- tests
------------------------------------------------------------------------

-- A neutral auction house scan with own auctions, bid-only rows, fractional prices and
-- an item ID that has to come from the link.
do
    local rows = {
        { 14047, 20, 52000, name = "符文布", q = 1 }, -- 20 Runecloth @ 2600
        { 14047, 1, 1430 },              -- fishing order, kept (the server decides)
        { 14047, 3, 7801 },              -- 2600.33 → 2600, merged with the first level
        { 14047, 3, 7803 },              -- 2601
        { 14047, 5, 99999, "Thrall" },   -- own auction: skipped
        { 14047, 5, 99999, "x", "thrall-thunderbluff" }, -- own (full name, case-insensitive): skipped
        { 13468, 1, 0 },                 -- bid only: skipped
        { 13468, 2, 1700000, name = "黑莲花", q = 2 }, -- 850000 each
        { 0, 4, 400, nil, nil, link = "|cff1eff00|Hitem:7078::::::::60:::::|h[Essence of Fire]|h|r" },
    }
    for i = 1, 12 do rows[#rows + 1] = { 4338, 1, 900 + i } end -- 12 levels of Mageweave
    resetEnv({ rows = rows, npcFaction = nil, npcGUID = "Creature-0-1-2-3-8719-0000" })
    local A, f = load()
    check(f.events.REPLICATE_ITEM_LIST_UPDATE and f.events.AUCTION_HOUSE_SHOW, "events registered")
    fire(f, "ADDON_LOADED", "AZDAQ")
    check(AZDAQ_DB.format == 1 and AZDAQ_DB.settings.keep == 24, "db initialised")
    A.SLICE_ROWS = 4 -- force several slices
    fire(f, "AUCTION_HOUSE_SHOW")
    check(A.state.ahFaction == "N", "goblin auctioneer → neutral, got " .. tostring(A.state.ahFaction))
    fire(f, "REPLICATE_ITEM_LIST_UPDATE")
    fire(f, "REPLICATE_ITEM_LIST_UPDATE") -- debounced: one read
    runTimers()
    check(#AZDAQ_DB.snapshots == 1, "one snapshot saved, got " .. #AZDAQ_DB.snapshots)
    local s = AZDAQ_DB.snapshots[1]
    check(s.v == 1 and s.t == clock and s.mk == "forever:5:100" and s.fx == "N" and s.src == "az", "snapshot header")
    check(s.ob == "Player-4395-0A1B2C3D", "observer GUID kept locally (azdaq-import hashes it)")
    local cloth = s.items[14047]
    check(cloth and cloth.p == 1430 and cloth.q == 27, "cloth min/qty, got " .. tostring(cloth and cloth.p) .. "/" .. tostring(cloth and cloth.q))
    check(cloth and #cloth.d == 3 and cloth.d[1][1] == 1430 and cloth.d[2][1] == 2600 and cloth.d[2][2] == 23 and cloth.d[3][1] == 2601,
        "cloth depth merged and sorted")
    check(s.items[13468] and s.items[13468].p == 850000 and s.items[13468].q == 2, "lotus: bid-only row skipped")
    check(s.items[7078] and s.items[7078].p == 100, "item ID read from link")
    check(cloth and cloth.nm == "符文布" and cloth.ql == 1 and cloth.c == 7 and cloth.sc == 5, "cloth name, quality, class recorded")
    check(s.items[13468].nm == "黑莲花" and s.items[13468].sc == 9, "lotus meta")
    check(s.items[7078].nm == nil and s.items[7078].c == 7, "no name in row: class still recorded")
    check(s.items[4338] and #s.items[4338].d == 8 and s.items[4338].q == 12, "depth capped at 8 levels, qty counts all")
    check(s.n == 4 and s.rows == #rows, "counts")
    local said = table.concat(chat, "\n")
    check(said:find("中立拍卖行 4 种物品", 1, true), "chat summary: " .. said)

    -- The same buffer again (late item info) is not a new scan.
    fire(f, "REPLICATE_ITEM_LIST_UPDATE"); runTimers()
    check(#AZDAQ_DB.snapshots == 1, "same buffer not saved twice")
end

-- Faction auctioneer, keep limit, /azdaq commands, incomplete reads.
do
    resetEnv({ rows = { { 14047, 1, 2500 } }, npcFaction = "Horde", npcGUID = "Creature-0-1-2-3-4-5" })
    local A, f = load()
    fire(f, "ADDON_LOADED", "AZDAQ")
    fire(f, "AUCTION_HOUSE_SHOW")
    check(A.state.ahFaction == "H", "horde auctioneer → H")

    SlashCmdList.AZDAQ("keep 5")
    check(AZDAQ_DB.settings.keep == 5, "keep 5")
    SlashCmdList.AZDAQ("keep 2")
    check(AZDAQ_DB.settings.keep == 5 and lastChat():find("用法", 1, true), "keep below 5 rejected")
    for i = 1, 7 do
        clock = clock + 900
        rows[1] = nil
        _G.rows = { { 14047, i, 2500 * i } } -- different buffer each time
        fire(f, "REPLICATE_ITEM_LIST_UPDATE"); runTimers()
    end
    check(#AZDAQ_DB.snapshots == 5, "keeps only 5, got " .. #AZDAQ_DB.snapshots)
    check(AZDAQ_DB.snapshots[1].items[14047].q == 3 and AZDAQ_DB.snapshots[5].items[14047].q == 7, "oldest dropped first")
    clock = clock + 901 -- past the full-scan cooldown left by the last capture
    check(AZDAQ_DB.snapshots[5].fx == "H", "faction H recorded")

    SlashCmdList.AZDAQ("scan")
    check(_G.replicateCalls == 1 and A.state.selfScan, "/azdaq scan calls ReplicateItems")
    clock = clock + 900
    _G.rows = { { 13468, 1, 900000 } }
    fire(f, "REPLICATE_ITEM_LIST_UPDATE"); runTimers()
    check(AZDAQ_DB.snapshots[5].via == "azdaq", "scan started by AZDAQ is labelled")

    fire(f, "AUCTION_HOUSE_CLOSED")
    SlashCmdList.AZDAQ("scan")
    check(_G.replicateCalls == 1 and lastChat():find("请先打开拍卖行", 1, true), "/azdaq scan needs the auction house open")

    -- Half the rows fail to read (auction house closed mid-read): nothing saved.
    clock = clock + 900
    _G.rows = { { 14047, 1, 2500 }, { broken = true }, { broken = true } }
    local before = #AZDAQ_DB.snapshots
    fire(f, "REPLICATE_ITEM_LIST_UPDATE"); runTimers()
    check(#AZDAQ_DB.snapshots == before and lastChat():find("不完整", 1, true), "incomplete read discarded")

    SlashCmdList.AZDAQ("")
    check(chat[#chat - 1]:find("已保存 5/5", 1, true) or lastChat():find("已保存 5/5", 1, true), "status shows count")
    SlashCmdList.AZDAQ("clear")
    check(#AZDAQ_DB.snapshots == 0, "clear")
end

-- The "艾斯达克同步" button on the auction house window.
do
    resetEnv({ rows = {}, npcFaction = "Alliance", npcGUID = "Creature-0-9" })
    local A, f = load()
    fire(f, "ADDON_LOADED", "AZDAQ")
    check(A.button == nil, "no button before the auction house opens")
    fire(f, "AUCTION_HOUSE_SHOW")
    local b = A.button
    check(b and b.parent == AuctionHouseFrame and b.template == "UIPanelButtonTemplate", "button created on the auction house frame")
    check(b.point[1] == "RIGHT" and b.point[2] == AuctionHouseFrame.SearchBar.FavoritesSearchButton and b.point[3] == "LEFT",
        "button sits inside the window, left of the search bar's star")
    check(b.strata == "HIGH" and b.level == 25 and b.movable and b.dragButton == "LeftButton", "drawn above other panels, draggable")

    -- Plain drag does nothing; Shift + drag moves and saves the position.
    b.scripts.OnDragStart(b)
    check(not b.moving, "drag without Shift does not move")
    _G.shiftDown = true
    b.scripts.OnDragStart(b)
    check(b.moving, "Shift + drag moves")
    b.left, b.top = 400, 650
    b.scripts.OnDragStop(b)
    check(AZDAQ_DB.settings.button.x == 300 and AZDAQ_DB.settings.button.y == -50, "position saved relative to the window")
    check(b.point[1] == "TOPLEFT" and b.point[3] == "TOPLEFT" and b.point[4] == 300 and b.point[5] == -50, "re-anchored at the saved spot")
    SlashCmdList.AZDAQ("button reset")
    check(AZDAQ_DB.settings.button == nil and b.point[1] == "RIGHT" and b.point[3] == "LEFT", "/azdaq button reset")
    _G.shiftDown = false
    check(b.text == "艾斯达克同步" and b.enabled, "ready: " .. tostring(b.text))
    check(_G.lastTicker and not _G.lastTicker.cancelled, "countdown ticker running while open")

    b.scripts.OnEnter(b)
    check(tooltipLines[1] == "艾斯达克 AZDAQ" and #tooltipLines >= 4, "tooltip")

    _G.rows = {}
    for i = 1, 10 do _G.rows[i] = { 14047, 1, 2500 + i } end
    A.SLICE_ROWS = 4
    b:Click()
    check(_G.replicateCalls == 1, "click starts a full scan")
    check(b.text == "等待数据…" and not b.enabled, "waiting for the game's data right after starting: " .. tostring(b.text))
    check(lastChat():find("重载以上传", 1, true), "start message says when to reload: " .. lastChat())
    b:Click()
    check(_G.replicateCalls == 1, "disabled button does nothing")
    clock = clock + 301 -- the data never came (e.g. the scan was refused): fall back to the cooldown
    A.UpdateButton()
    check(b.text:find("^冷却") and not b.enabled, "waiting gives up after 5 minutes: " .. tostring(b.text))
    clock = clock - 301
    A.UpdateButton()
    check(b.text == "等待数据…", "still waiting within 5 minutes: " .. tostring(b.text))

    fire(f, "REPLICATE_ITEM_LIST_UPDATE")
    local quiet = table.remove(timers, 1); quiet.fn()          -- quiet period over: first slice
    check(b.text:find("^读取中") and not b.enabled, "reading shows progress: " .. tostring(b.text))
    runTimers()
    check(#AZDAQ_DB.snapshots == 1 and AZDAQ_DB.snapshots[1].via == "azdaq", "scan saved")
    check(b.text == "重载以上传" and b.enabled, "after saving: " .. tostring(b.text))
    check(not A.state.waiting, "reading clears the waiting state")
    b:Click()
    check(reloads == 1, "reload button reloads the UI")

    clock = clock + 901
    _G.lastTicker.fn()
    check(b.text == "艾斯达克同步" and b.enabled, "after the cooldown it is ready again: " .. tostring(b.text))

    clock = clock - 300 -- pretend we are back inside the cooldown
    SlashCmdList.AZDAQ("scan")
    check(_G.replicateCalls == 1 and lastChat():find("还要等", 1, true), "/azdaq scan respects the cooldown: " .. lastChat())

    fire(f, "AUCTION_HOUSE_CLOSED")
    check(_G.lastTicker.cancelled, "ticker stops when the window closes")
    fire(f, "AUCTION_HOUSE_SHOW")
    check(A.button == b, "button reused, not created twice")
end

-- An auction house window without a search bar: falls back to the window's top-left area.
do
    resetEnv({ noSearchBar = true, npcFaction = "Horde", npcGUID = "x" })
    local A, f = load()
    fire(f, "ADDON_LOADED", "AZDAQ")
    fire(f, "AUCTION_HOUSE_SHOW")
    check(A.button and A.button.point[1] == "TOPLEFT" and A.button.point[3] == "TOPLEFT", "fallback position inside the window")
end

-- Missing names: requested after the scan and written into the saved scan.
do
    local rows = { { 14047, 5, 13000, name = "符文布", q = 1 } }
    for id = 50001, 50090 do rows[#rows + 1] = { id, 1, 1000, q = -1 } end -- 90 items without a name
    local server = {}
    for id = 50001, 50089 do server[id] = { "物品" .. id, 2 } end         -- 50090 never loads
    resetEnv({ rows = rows, npcFaction = "Alliance", npcGUID = "c", serverNames = server })
    local A, f = load()
    A.CollectTooltips = function() return 0 end -- these tests count name requests only
    A.NAME_BATCH = 25
    fire(f, "ADDON_LOADED", "AZDAQ")
    fire(f, "AUCTION_HOUSE_SHOW")
    fire(f, "REPLICATE_ITEM_LIST_UPDATE"); runTimers()
    local s = AZDAQ_DB.snapshots[1]
    check(#requested == 91, "90 requests, then one retry for the item that never loads; got " .. #requested)
    check(s.items[50001].nm == "物品50001" and s.items[50001].ql == 2, "name and quality filled in after loading")
    check(s.items[50090].nm == nil and s.items[14047].nm == "符文布", "unknown stays empty; known untouched")
    check(lastChat():find("新增 89 个", 1, true) and lastChat():find("还有 1 个", 1, true), "summary: " .. lastChat())
    check(A.state.unsaved >= 1, "filled names wait for /reload")

    -- Next login: the last item has become available; the backfill fills it quietly.
    resetEnv({ db = AZDAQ_DB, serverNames = { [50090] = { "迟到的物品", 3 } } })
    A, f = load()
    A.CollectTooltips = function() return 0 end -- these tests count name requests only
    fire(f, "ADDON_LOADED", "AZDAQ")
    fire(f, "PLAYER_ENTERING_WORLD", true, false)
    fire(f, "PLAYER_ENTERING_WORLD", false, false) -- zoning again does not start another run
    runTimers()
    check(AZDAQ_DB.snapshots[1].items[50090].nm == "迟到的物品" and #requested == 1, "login backfill: " .. #requested .. " requests")
    -- Nothing missing: no requests, no chat.
    local before = #chat
    check(A.RequestNames(true) == 0 and #chat == before, "nothing to do is silent")

    -- Late answers: a second round picks them up; a round with no progress stops retrying.
    local rows2 = {}
    for id = 60001, 60010 do rows2[#rows2 + 1] = { id, 1, 1000, q = -1 } end
    local fast, slow = {}, {}
    for id = 60001, 60005 do fast[id] = { "快" .. id, 1 } end
    for id = 60006, 60009 do slow[id] = { "慢" .. id, 1 } end -- 60010 never answers
    resetEnv({ rows = rows2, npcFaction = "Alliance", npcGUID = "c", serverNames = fast })
    _G.slowNames, _G.slowSeen = slow, nil
    A, f = load()
    A.CollectTooltips = function() return 0 end -- these tests count name requests only
    fire(f, "ADDON_LOADED", "AZDAQ")
    fire(f, "AUCTION_HOUSE_SHOW")
    fire(f, "REPLICATE_ITEM_LIST_UPDATE"); runTimers()
    local items2 = AZDAQ_DB.snapshots[#AZDAQ_DB.snapshots].items
    check(items2[60006].nm == "慢60006" and items2[60005].nm == "快60005" and items2[60010].nm == nil, "second round fills late answers")
    check(#requested == 10 + 5 + 1, "round 1: 10, round 2: 5 still missing, round 3: 1; got " .. #requested)
    check(lastChat():find("新增 9 个", 1, true) and lastChat():find("还有 1 个", 1, true), "summary after retries: " .. lastChat())
    _G.slowNames = nil

end

-- No auction house frame (unexpected client): no button, no error.
do
    resetEnv({ noAHFrame = true, npcFaction = "Horde", npcGUID = "x" })
    local A, f = load()
    fire(f, "ADDON_LOADED", "AZDAQ")
    fire(f, "AUCTION_HOUSE_SHOW")
    check(A.button == nil and A.state.ahFaction == "H", "works without a button")
end

-- A database from an unknown future format is replaced, not misread; settings repaired.
do
    resetEnv({ db = { format = 99, snapshots = { "junk" } } })
    local _, f = load()
    fire(f, "ADDON_LOADED", "AZDAQ")
    check(AZDAQ_DB.format == 1 and #AZDAQ_DB.snapshots == 0, "unknown format replaced")
    resetEnv({ db = { format = 1, snapshots = {}, settings = { keep = "x" } } })
    _, f = load()
    fire(f, "ADDON_LOADED", "AZDAQ")
    check(AZDAQ_DB.settings.keep == 24, "bad setting repaired")
    fire(f, "ADDON_LOADED", "SomeOtherAddon")
end

-- Updating from 0.4.1: the old default of 12 scans becomes 24; a number the player chose stays.
do
    local function upgraded(version, keep)
        resetEnv({ db = { format = 1, snapshots = {}, settings = { keep = keep, maxDepth = 8 }, addonVersion = version } })
        local _, f = load()
        fire(f, "ADDON_LOADED", "AZDAQ")
        return AZDAQ_DB.settings.keep
    end
    check(upgraded("0.4.1", 12) == 24, "old default raised on update")
    check(upgraded("0.3.0", 12) == 24, "old default raised from an older version too")
    check(upgraded("0.4.1", 8) == 8, "a chosen number is kept on update")
    check(upgraded("0.4.1", 48) == 48, "a larger chosen number is kept on update")
    check(upgraded("0.4.2", 12) == 12, "12 chosen after the update is kept")
    check(upgraded(nil, 12) == 24, "old default raised in data from before versions were saved")
    check(AZDAQ_DB.addonVersion == "0.4.2", "version recorded")
end

-- No game rules API: falls back to a per-realm market.
do
    resetEnv({})
    _G.C_GameRules = nil
    local A = load()
    check(A.MarketKey() == "realm:5:Thunder Bluff", "fallback market, got " .. A.MarketKey())
end

------------------------------------------------------------------------
-- optional: write a SavedVariables file like the game does, for azdaq-import tests
------------------------------------------------------------------------

local function serialize(v, indent)
    indent = indent or ""
    local t = type(v)
    if t == "string" then return string.format("%q", v):gsub("\\\n", "\\n") end
    if t == "number" then
        if v == math.floor(v) then return string.format("%d", v) end
        return string.format("%.17g", v)
    end
    if t == "boolean" or t == "nil" then return tostring(v) end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
        if type(a) == type(b) then return a < b end
        return type(a) == "number"
    end)
    local out = { "{\n" }
    local inner = indent .. "\t"
    for _, k in ipairs(keys) do
        local key = type(k) == "string" and ("[" .. string.format("%q", k) .. "]") or ("[" .. k .. "]")
        out[#out + 1] = inner .. key .. " = " .. serialize(v[k], inner) .. ",\n"
    end
    out[#out + 1] = indent .. "}"
    return table.concat(out)
end

-- Tooltips: read once per item after its name is known; colours kept except the red
-- "you do not meet this requirement", which depends on who scanned.
do
    local tips = {
        [13468] = { lines = {
            { leftText = "黑莲花", leftColor = { r = 0.12, g = 1, b = 0 } },
            { leftText = "|cffffffff需要|r 草药学 (300)", leftColor = { r = 1, g = 0.125, b = 0.125 } },
            { leftText = "   " },
            { leftText = "装备：+10 耐力", leftColor = { r = 0, g = 1, b = 0 }, rightText = "双手", rightColor = { r = 1, g = 1, b = 1 } },
        } },
    }
    resetEnv({ rows = { { 13468, 2, 1700000, name = "黑莲花", q = 2 }, { 14047, 1, 2600 } },
        npcFaction = "Alliance", npcGUID = "c", tips = tips })
    local A, f = load()
    fire(f, "ADDON_LOADED", "AZDAQ")
    fire(f, "AUCTION_HOUSE_SHOW")
    fire(f, "REPLICATE_ITEM_LIST_UPDATE")
    runTimers()
    local t = AZDAQ_DB.tooltips[13468]
    check(t and t.v == 1 and t.t == clock and #t.lines == 3, "tooltip saved, blank line dropped: " .. tostring(t and #t.lines))
    check(t and t.lines[1].l == "黑莲花" and t.lines[1].lc == "1fff00", "name line with quality colour")
    check(t and t.lines[2].l == "需要 草药学 (300)" and t.lines[2].lc == nil, "colour codes stripped, red requirement stored plain")
    check(t and t.lines[3].l == "装备：+10 耐力" and t.lines[3].lc == "00ff00" and t.lines[3].r == "双手" and t.lines[3].rc == nil,
        "right column kept, white is the default")
    check(AZDAQ_DB.tooltips[14047] == nil, "no tooltip for an item without a name")
    check(A.CollectTooltips() == 0, "tooltips are read once")

    _G.C_TooltipInfo = nil -- older clients: read a hidden tooltip frame instead
    AZDAQ_DB.tooltips = {}
    check(A.CollectTooltips() == 1, "fallback collects")
    runTimers()
    t = AZDAQ_DB.tooltips[13468]
    check(t and #t.lines == 3 and t.lines[3].r == "双手" and t.lines[2].lc == nil, "hidden tooltip fallback")

    local lotusTip = _G.tips[13468]
    _G.tips[13468] = nil -- the client has not loaded the item: try again later
    AZDAQ_DB.tooltips = {}
    A.CollectTooltips(); runTimers()
    check(AZDAQ_DB.tooltips[13468] == nil and not A.state.tipping, "unloaded item skipped for now")

    -- Not loaded on the first try, but the load request makes the server send it: read next round.
    _G.C_TooltipInfo = { GetItemByID = function(id) return _G.tips[id] end }
    _G.serverTips = { [13468] = lotusTip }
    _G.requested = {}
    AZDAQ_DB.tooltips = {}
    A.CollectTooltips(); runTimers()
    check(_G.requested[1] == 13468, "unloaded item requested from the server")
    check(AZDAQ_DB.tooltips[13468] and #AZDAQ_DB.tooltips[13468].lines == 3 and not A.state.tipping,
        "tooltip read on the retry round")
    _G.serverTips = nil
end

if arg[1] then
    clock = 1796112000
    resetEnv({ rows = {
        { 14047, 60, 156000, name = "符文布", q = 1 }, { 14047, 1, 1430 }, { 14047, 20, 52020 },
        { 13468, 2, 1700000, name = "黑莲花", q = 2 }, { 7078, 22, 994620, name = "火焰精华", q = 1 },
    }, npcFaction = "Horde", npcGUID = "Creature-0-1" })
    local _, f = load()
    fire(f, "ADDON_LOADED", "AZDAQ")
    fire(f, "AUCTION_HOUSE_SHOW")
    fire(f, "REPLICATE_ITEM_LIST_UPDATE"); runTimers()
    clock = clock + 3600
    _G.npcFaction, _G.npcGUID = nil, "Creature-0-2"
    fire(f, "AUCTION_HOUSE_SHOW")
    _G.rows = { { 14047, 10, 30000 }, { 13468, 1, 950000 } }
    fire(f, "REPLICATE_ITEM_LIST_UPDATE"); runTimers()
    local fh = assert(io.open(arg[1], "w"))
    fh:write("\nAZDAQ_DB = " .. serialize(AZDAQ_DB) .. "\n")
    fh:close()
    print("wrote " .. arg[1])
end

print(("%d passed, %d failed"):format(passed, failures))
os.exit(failures == 0 and 0 or 1)
