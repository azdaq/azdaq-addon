-- AZDAQ: the settings page under 设置选项 → 插件 → 艾斯达克 (also "/azdaq config").
-- Only widgets every client version has are used (check buttons, panel buttons, text):
-- sliders and dropdowns changed between versions, so the percentage has − / + buttons.
-- The page is built the first time it is shown; if that fails the rest of the addon
-- keeps working and every setting is still reachable through AZDAQ_DB.settings.
--
-- Written for the WoW Lua 5.1 runtime (no goto, no //, no bit operators).

local _, ns = ...
local A = ns.AZDAQ

A.OPTIONS_TITLE = "艾斯达克 AZDAQ"
A.PCT_MIN, A.PCT_MAX, A.PCT_STEP = 50, 150, 1

local SPEED_NAMES = { "标准扫描（默认）", "高速扫描", "极速扫描" }

local function text(parent, font, str, r, g, b)
    local fs = parent:CreateFontString(nil, "ARTWORK", font or "GameFontHighlight")
    fs:SetJustifyH("LEFT")
    fs:SetText(str or "")
    if r then fs:SetTextColor(r, g, b) end
    return fs
end

-- BuildOptions creates the widgets inside panel. A.optionWidgets lets tests (and
-- A.RefreshOptions) reach them.
function A.BuildOptions(panel)
    local s = A.Settings()
    local w = { checks = {}, speeds = {} }
    A.optionWidgets = w
    local y = -16

    local title = text(panel, "GameFontNormalLarge", "|cffe2b558艾斯达克 AZDAQ|r  v" .. A.VERSION)
    title:SetPoint("TOPLEFT", 16, y)
    local hint = text(panel, "GameFontDisableSmall", "输入 /azdaq config 快速打开")
    hint:SetPoint("TOPRIGHT", -16, y - 4)
    y = y - 24
    local sub = text(panel, "GameFontHighlightSmall", "拍卖行扫描、鼠标提示与卖店推荐。只记录价格，不记录卖家；不会自动买卖。", 0.8, 0.8, 0.8)
    sub:SetPoint("TOPLEFT", 16, y)
    y = y - 26

    local function header(str, right)
        local h = text(panel, "GameFontNormal", str)
        h:SetPoint("TOPLEFT", 16, y)
        local r
        if right then
            r = text(panel, "GameFontDisableSmall", right)
            r:SetPoint("TOPRIGHT", -16, y - 2)
        end
        y = y - 22
        return h, r
    end

    local function note(str)
        local n = text(panel, "GameFontHighlightSmall", str, 0.7, 0.7, 0.7)
        n:SetPoint("TOPLEFT", 46, y)
        n:SetPoint("RIGHT", panel, "RIGHT", -16, 0)
        if n.SetWordWrap then n:SetWordWrap(true) end
        y = y - 30
        return n
    end

    -- check adds a check button for settings[key] at column col (0, 1 or 2) of the row.
    local function check(key, label, col, onChange)
        local cb = CreateFrame("CheckButton", "AZDAQOption_" .. key, panel, "UICheckButtonTemplate")
        cb:SetSize(24, 24)
        cb:SetPoint("TOPLEFT", 18 + (col or 0) * 200, y)
        cb:SetChecked(s[key] and true or false)
        local l = text(cb, "GameFontHighlight", label)
        l:SetPoint("LEFT", cb, "RIGHT", 4, 0)
        cb:SetScript("OnClick", function(self)
            A.Settings()[key] = self:GetChecked() and true or false
            if onChange then onChange() end
        end)
        w.checks[key] = cb
        return cb
    end

    -- 拍卖行扫描
    header("拍卖行扫描")
    check("autoScan", "打开拍卖行时自动扫描")
    y = y - 24
    note("默认关闭。勾选后，过了游戏的 15 分钟冷却再打开拍卖行，会自动扫描一次。不勾选时只在你点“艾斯达克同步”按钮时才扫描。")
    local sl = text(panel, "GameFontHighlight", "读取速度")
    sl:SetPoint("TOPLEFT", 22, y - 4)
    local sr = text(panel, "GameFontDisableSmall", "越快读完越早，但读取时画面可能短暂掉帧")
    sr:SetPoint("TOPRIGHT", -16, y - 6)
    y = y - 24
    for i = 1, 3 do
        local b = CreateFrame("Button", "AZDAQOption_speed" .. i, panel, "UIPanelButtonTemplate")
        b:SetSize(180, 22)
        b:SetPoint("TOPLEFT", 22 + (i - 1) * 190, y)
        b:SetScript("OnClick", function()
            A.Settings().speed = i
            A.RefreshOptions()
        end)
        w.speeds[i] = b
    end
    y = y - 36

    -- 第三方插件联动
    local _, auc = header("第三方插件联动", "")
    w.auctionator = auc
    check("fillAuctionator", "扫描完成后把价格写入 Auctionator")
    y = y - 24
    note("默认关闭。勾选后，用“艾斯达克同步”按钮扫完本阵营拍卖行时，把最低价写进 Auctionator 的价格库（中立拍卖行不写）。")

    -- 鼠标提示
    header("鼠标提示")
    check("tipMin", "显示拍卖最低价", 0)
    check("tipLowAvg", "显示低价区均价", 1)
    check("tipVendor", "显示卖店单价", 2)
    y = y - 26
    check("tipChange", "显示 24 小时涨幅", 0)
    check("tipQty", "显示在售量", 1)
    check("tipTrend", "显示 7 天走势图", 2)
    y = y - 30
    w.data = text(panel, "GameFontHighlightSmall", "")
    w.data:SetPoint("TOPLEFT", 22, y)
    w.data:SetPoint("RIGHT", panel, "RIGHT", -16, 0)
    y = y - 28

    -- 卖店推荐
    header("卖店推荐（商人对话）")
    check("vendorHint", "在商人窗口显示“推荐卖店”按钮")
    y = y - 28
    w.pct = text(panel, "GameFontHighlight", "")
    w.pct:SetPoint("TOPLEFT", 22, y - 4)
    local function pctButton(label, x, delta)
        local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
        b:SetSize(44, 22)
        b:SetPoint("TOPLEFT", x, y)
        b:SetText(label)
        b:SetScript("OnClick", function()
            A.SetVendorPct(A.Settings().vendorPct + delta * ((IsShiftKeyDown and IsShiftKeyDown()) and 10 or A.PCT_STEP))
            A.RefreshOptions()
        end)
        return b
    end
    w.minus = pctButton("−", 300, -1)
    w.plus = pctButton("+", 348, 1)
    local reset = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    reset:SetSize(80, 22)
    reset:SetPoint("TOPLEFT", 400, y)
    reset:SetText("恢复 95%")
    reset:SetScript("OnClick", function()
        A.SetVendorPct(A.DEFAULTS.vendorPct)
        A.RefreshOptions()
    end)
    w.reset = reset
    y = y - 26
    note("卖店价不低于“拍卖行最低价 × 这个比例”的背包物品会让按钮闪烁。只提示，不会自动出售。按住 Shift 点 − / + 一次调 10%。")

    A.RefreshOptions()
    return w
end

-- SetVendorPct keeps the percentage within 50–150.
function A.SetVendorPct(n)
    n = math.floor((tonumber(n) or A.DEFAULTS.vendorPct) + 0.5)
    if n < A.PCT_MIN then n = A.PCT_MIN end
    if n > A.PCT_MAX then n = A.PCT_MAX end
    A.Settings().vendorPct = n
    return n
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
    w.pct:SetText(("卖店价高于“拍卖行价格 × %d%%”就闪烁"):format(s.vendorPct))
    if w.auctionator then
        w.auctionator:SetText((Auctionator and Auctionator.Database) and "已检测到 Auctionator" or "未检测到 Auctionator 插件（启用后生效）")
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
