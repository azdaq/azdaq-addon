-- AZDAQ: the settings page under 设置选项 → 插件 → 艾斯达克 (also "/azdaq config").
-- Only widgets every client version has are used (check buttons, panel buttons, text and
-- flat-colour textures): sliders, dropdowns and backdrops changed between versions.
-- The page is built the first time it is shown; if that fails the rest of the addon
-- keeps working and every setting is still reachable through AZDAQ_DB.settings.
--
-- Written for the WoW Lua 5.1 runtime (no goto, no //, no bit operators).

local _, ns = ...
local A = ns.AZDAQ

A.OPTIONS_TITLE = "艾斯达克 AZDAQ"
A.SOURCE_URL = "https://github.com/azdaq"
A.SITE_URL = "https://www.azdaq.cn"

local SPEED_NAMES = { "标准扫描（默认）", "高速扫描", "极速扫描" }

local function text(parent, font, str, r, g, b)
    local fs = parent:CreateFontString(nil, "ARTWORK", font or "GameFontHighlight")
    fs:SetJustifyH("LEFT")
    fs:SetText(str or "")
    if r then fs:SetTextColor(r, g, b) end
    return fs
end

-- fill paints a flat colour; where is a function that anchors the texture.
local function fill(frame, layer, r, g, b, a, where)
    if not frame.CreateTexture then return nil end
    local t = frame:CreateTexture(nil, layer)
    if not t then return nil end
    if t.SetColorTexture then t:SetColorTexture(r, g, b, a) else t:SetTexture(r, g, b, a) end
    where(t)
    return t
end

-- section draws one boxed group: a dark panel with a thin border, a title bar with a gold
-- mark on its left and an optional note on its right. Returns the box and that note.
local HEAD_H = 26
local function section(panel, y, height, title, right)
    local box = CreateFrame("Frame", nil, panel)
    box:SetPoint("TOPLEFT", panel, "TOPLEFT", 14, y)
    box:SetPoint("RIGHT", panel, "RIGHT", -14, 0)
    box:SetHeight(height)
    fill(box, "BACKGROUND", 0.03, 0.04, 0.07, 0.62, function(t) t:SetAllPoints(box) end)
    fill(box, "BORDER", 0.13, 0.17, 0.27, 0.85, function(t) -- title bar
        t:SetPoint("TOPLEFT", 1, -1)
        t:SetPoint("TOPRIGHT", -1, -1)
        t:SetHeight(HEAD_H)
    end)
    fill(box, "ARTWORK", 0.89, 0.71, 0.35, 1, function(t) -- gold mark
        t:SetPoint("TOPLEFT", 9, -7)
        t:SetSize(3, HEAD_H - 12)
    end)
    local function edge(a, b, w, h) -- 1-pixel border
        fill(box, "BORDER", 0.32, 0.36, 0.47, 0.75, function(t)
            t:SetPoint(a, box, a, 0, 0)
            t:SetPoint(b, box, b, 0, 0)
            if w then t:SetWidth(w) else t:SetHeight(h) end
        end)
    end
    edge("TOPLEFT", "TOPRIGHT", nil, 1)
    edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
    edge("TOPLEFT", "BOTTOMLEFT", 1, nil)
    edge("TOPRIGHT", "BOTTOMRIGHT", 1, nil)
    local h = text(box, "GameFontNormal", title)
    h:SetPoint("TOPLEFT", 20, -7)
    local r
    if right then
        r = text(box, "GameFontDisableSmall", right)
        r:SetPoint("TOPRIGHT", -12, -9)
    end
    return box, r
end

-- BuildOptions creates the widgets inside panel. A.optionWidgets lets tests (and
-- A.RefreshOptions) reach them.
function A.BuildOptions(panel)
    local s = A.Settings()
    local w = { checks = {}, speeds = {}, boxes = {} }
    A.optionWidgets = w
    local GAP = 14 -- space between sections

    local title = text(panel, "GameFontNormalLarge", "|cffe2b558艾斯达克 AZDAQ|r  |cff888888v" .. A.VERSION .. "|r")
    title:SetPoint("TOPLEFT", 16, -14)
    local hint = text(panel, "GameFontDisableSmall", "输入 /azdaq config 快速打开")
    hint:SetPoint("TOPRIGHT", -16, -18)
    local sub = text(panel, "GameFontHighlightSmall", "拍卖行扫描与鼠标提示。只记录价格，不记录卖家；不会自动买卖。", 0.75, 0.75, 0.75)
    sub:SetPoint("TOPLEFT", 16, -38)

    -- The game cannot open a web page, so the addresses sit in boxes to copy from
    -- (click, Ctrl+C). Typing in a box changes nothing: the address is put back.
    local open = text(panel, "GameFontHighlight", "插件和同步程序的代码全部开源，欢迎查看：", 0.89, 0.71, 0.35)
    open:SetPoint("TOPLEFT", 16, -62)
    local tip = text(panel, "GameFontDisableSmall", "点一下输入框，按 Ctrl+C 复制")
    tip:SetPoint("TOPRIGHT", -16, -64)
    w.links = {}
    local function link(x, label, url, width)
        local l = text(panel, "GameFontHighlightSmall", label, 0.75, 0.75, 0.75)
        l:SetPoint("TOPLEFT", x, -90)
        local e = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
        e:SetSize(width, 20)
        e:SetPoint("TOPLEFT", x + 44, -84)
        e:SetAutoFocus(false)
        e:SetText(url)
        e:SetCursorPosition(0)
        e:SetScript("OnTextChanged", function(self, byUser)
            if byUser then
                self:SetText(url)
                self:HighlightText()
            end
        end)
        e:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
        e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
        e:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
        w.links[#w.links + 1] = e
        return e
    end
    link(18, "源码", A.SOURCE_URL, 220)
    link(310, "网站", A.SITE_URL, 190)
    local y = -118

    -- check adds a check button for settings[key] inside box, at column col (0, 1 or 2).
    local function check(box, by, key, label, col)
        local cb = CreateFrame("CheckButton", "AZDAQOption_" .. key, box, "UICheckButtonTemplate")
        cb:SetSize(24, 24)
        cb:SetPoint("TOPLEFT", box, "TOPLEFT", 14 + (col or 0) * 200, by)
        cb:SetChecked(s[key] and true or false)
        local l = text(cb, "GameFontHighlight", label)
        l:SetPoint("LEFT", cb, "RIGHT", 4, 0)
        cb:SetScript("OnClick", function(self)
            A.Settings()[key] = self:GetChecked() and true or false
        end)
        w.checks[key] = cb
        return cb
    end

    -- note is the grey explanation under a check button.
    local function note(box, by, str)
        local n = text(box, "GameFontHighlightSmall", str, 0.62, 0.62, 0.62)
        n:SetPoint("TOPLEFT", box, "TOPLEFT", 44, by)
        n:SetPoint("RIGHT", box, "RIGHT", -14, 0)
        if n.SetWordWrap then n:SetWordWrap(true) end
        if n.SetSpacing then n:SetSpacing(3) end
        return n
    end

    local function open(height, name, right)
        local box, r = section(panel, y, height, name, right)
        box.azTop = y -- where the box starts, for tests
        w.boxes[#w.boxes + 1] = box
        y = y - height - GAP
        return box, r
    end

    -- 拍卖行扫描
    local scan = open(178, "拍卖行扫描")
    check(scan, -HEAD_H - 10, "autoScan", "打开拍卖行时自动扫描")
    note(scan, -HEAD_H - 36, "默认关闭。勾选后，过了游戏的 15 分钟冷却再打开拍卖行，会自动扫描一次。不勾选时只在你点“艾斯达克同步”按钮时才扫描。")
    fill(scan, "ARTWORK", 0.32, 0.36, 0.47, 0.45, function(t) -- divider above the speed row
        t:SetPoint("TOPLEFT", 14, -HEAD_H - 76)
        t:SetPoint("TOPRIGHT", -14, -HEAD_H - 76)
        t:SetHeight(1)
    end)
    local sl = text(scan, "GameFontHighlight", "读取速度")
    sl:SetPoint("TOPLEFT", 18, -HEAD_H - 88)
    local sr = text(scan, "GameFontDisableSmall", "越快读完越早，但读取时画面可能短暂掉帧")
    sr:SetPoint("TOPRIGHT", -14, -HEAD_H - 90)
    for i = 1, 3 do
        local b = CreateFrame("Button", "AZDAQOption_speed" .. i, scan, "UIPanelButtonTemplate")
        b:SetSize(176, 24)
        b:SetPoint("TOPLEFT", scan, "TOPLEFT", 16 + (i - 1) * 186, -HEAD_H - 112)
        b:SetScript("OnClick", function()
            A.Settings().speed = i
            A.RefreshOptions()
        end)
        w.speeds[i] = b
    end

    -- 第三方插件联动
    local link, auc = open(104, "第三方插件联动", "")
    w.auctionator = auc
    check(link, -HEAD_H - 10, "fillAuctionator", "扫描完成后把价格写入 Auctionator")
    note(link, -HEAD_H - 36, "默认关闭。勾选后，用“艾斯达克同步”按钮扫完本阵营拍卖行时，把最低价写进 Auctionator 的价格库（中立拍卖行不写）。")

    -- 鼠标提示
    local tips = open(152, "鼠标提示", "鼠标指向物品时，在提示框里多显示的内容")
    check(tips, -HEAD_H - 10, "tipMin", "显示拍卖最低价", 0)
    check(tips, -HEAD_H - 10, "tipLowAvg", "显示低价区均价", 1)
    check(tips, -HEAD_H - 10, "tipVendor", "显示卖店单价", 2)
    check(tips, -HEAD_H - 38, "tipChange", "显示 24 小时涨幅 |cffe2b558*|r", 0)
    check(tips, -HEAD_H - 38, "tipQty", "显示在售量", 1)
    check(tips, -HEAD_H - 38, "tipTrend", "显示 7 天走势图 |cffe2b558*|r", 2)
    -- These two need the website's history, which only the sync program can bring in.
    w.needSync = text(tips, "GameFontHighlightSmall",
        "|cffe2b558*|r 带星号的两项需要配套的“艾斯达克同步”程序：它把网站最近 7 天的价格写进插件。其余几项只用你自己的扫描。", 0.62, 0.62, 0.62)
    w.needSync:SetPoint("TOPLEFT", tips, "TOPLEFT", 18, -HEAD_H - 70)
    w.needSync:SetPoint("RIGHT", tips, "RIGHT", -14, 0)
    if w.needSync.SetWordWrap then w.needSync:SetWordWrap(true) end
    fill(tips, "ARTWORK", 0, 0, 0, 0.35, function(t) -- strip behind the data status
        t:SetPoint("BOTTOMLEFT", 1, 1)
        t:SetPoint("BOTTOMRIGHT", -1, 1)
        t:SetHeight(26)
    end)
    w.data = text(tips, "GameFontHighlightSmall", "")
    w.data:SetPoint("BOTTOMLEFT", 18, 8)
    w.data:SetPoint("RIGHT", tips, "RIGHT", -14, 0)

    A.RefreshOptions()
    return w
end

-- RefreshOptions shows the current settings on the page.
function A.RefreshOptions()
    local w = A.optionWidgets
    if not w then return end
    local s = A.Settings()
    for key, cb in pairs(w.checks) do cb:SetChecked(s[key] and true or false) end
    for i, b in ipairs(w.speeds) do
        b:SetText((s.speed == i and "[当前] " or "") .. SPEED_NAMES[i])
    end
    if w.auctionator then
        local found = Auctionator and Auctionator.Database
        w.auctionator:SetText(found and "已检测到 Auctionator" or "未检测到 Auctionator 插件（启用后生效）")
        w.auctionator:SetTextColor(found and 0.45 or 0.6, found and 0.85 or 0.6, found and 0.55 or 0.6)
    end
    local ok, status = A.DataStatus()
    w.data:SetText(status)
    w.data:SetTextColor(ok and 0.45 or 0.7, ok and 0.85 or 0.7, ok and 0.55 or 0.7)
end

-- RegisterOptions adds the page to the game's settings window.
function A.RegisterOptions()
    if A.optionsPanel or not CreateFrame then return A.optionsPanel end
    local panel = CreateFrame("Frame", "AZDAQOptionsPanel", UIParent)
    panel.name = A.OPTIONS_TITLE
    panel:Hide()
    panel:SetScript("OnShow", function(self)
        if not A.optionWidgets then
            local ok, err = pcall(A.BuildOptions, self)
            if not ok then A.Say("设置界面打不开：" .. tostring(err)) end
        else
            A.RefreshOptions()
        end
    end)
    A.optionsPanel = panel
    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        local category = Settings.RegisterCanvasLayoutCategory(panel, A.OPTIONS_TITLE)
        Settings.RegisterAddOnCategory(category)
        A.optionsCategory = category
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
    end
    return panel
end

-- OpenOptions opens the settings window on our page. Returns false when it cannot.
function A.OpenOptions()
    if not A.optionsPanel then pcall(A.RegisterOptions) end
    local cat = A.optionsCategory
    if cat and Settings and Settings.OpenToCategory then
        local id = (type(cat) == "table" and cat.GetID and cat:GetID()) or (type(cat) == "table" and cat.ID) or cat
        return pcall(Settings.OpenToCategory, id) and true or false
    end
    if InterfaceOptionsFrame_OpenToCategory and A.optionsPanel then
        InterfaceOptionsFrame_OpenToCategory(A.optionsPanel)
        InterfaceOptionsFrame_OpenToCategory(A.optionsPanel) -- the first call only opens the window on old clients
        return true
    end
    return false
end

A.On("PLAYER_LOGIN", function()
    local ok, err = pcall(A.RegisterOptions)
    if not ok then A.Say("设置界面注册失败：" .. tostring(err)) end
end)
