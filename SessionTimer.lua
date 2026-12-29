-- SessionTimer (formerly GoldRush): farming gold/hour tracker priced via Oribos Exchange (Retail / WoW Forever only).
local ADDON = ...

local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local floor, max, sort = math.floor, math.max, table.sort

local defaults = {
    source = "realm",      -- "realm" (OE realm market) or "region" (OE region market)
    minQuality = 0,        -- items below this quality are valued at vendor price only
    point = { "CENTER", "UIParent", "CENTER", 0, 0 },
    size = { 260, 180 },
    shown = true,
    flyout = false,        -- is the side panel open
    tab = "recent",        -- "recent" or "history"
    mobsOnly = false,      -- true: only count loot from mobs/bosses (mail is always excluded)
    history = {},          -- last HISTORY_MAX finished sessions, newest first
}
local db

local session = { running = false, elapsed = 0, since = nil, copper = 0, quests = 0, count = 0,
                  items = {}, recent = {}, startedAt = nil, zone = nil }

---------------------------------------------------------------------
-- Pricing
---------------------------------------------------------------------
local function HasOE() return type(_G.OEMarketInfo) == "function" end

-- Query Oribos Exchange's public global OEMarketInfo(item, resultTable).
-- Returns realmPrice, regionPrice in copper (either may be nil).
local function QueryOE(item)
    if not HasOE() then return end
    local t = {}
    local ok = pcall(_G.OEMarketInfo, item, t)
    if not ok then return end
    local realm, region = tonumber(t.market), tonumber(t.region)
    if realm and realm <= 0 then realm = nil end
    if region and region <= 0 then region = nil end
    return realm, region
end

local BIND_ON_PICKUP = (Enum and Enum.ItemBind and Enum.ItemBind.OnAcquire) or 1

-- returns unitPriceCopper, sourceLabel
local function UnitPrice(link)
    -- GetItemInfo: 1 name, 3 quality, 11 sellPrice, 14 bindType
    local name, _, quality, _, _, _, _, _, _, _, sell, _, _, bindType = GetItemInfo(link)
    -- Item data not cached yet: don't guess a price, it is looked up again on the next refresh.
    if not name then return 0, "loading" end
    sell = sell or 0
    -- Bind on pickup items can't be auctioned, so any market data for them (e.g. from before
    -- the item was made BoP) is stale: always use the vendor price.
    if bindType == BIND_ON_PICKUP then return sell, "vendor (BoP)" end
    if quality >= db.minQuality then
        local realm, region = QueryOE(link)
        local first, second = realm, region
        local l1, l2 = "OE realm", "OE region"
        if db.source == "region" then first, second, l1, l2 = region, realm, l2, l1 end
        if first then return first, l1 end
        if second then return second, l2 end
    end
    return sell, "vendor"
end

---------------------------------------------------------------------
-- Message parsing (built from the client's own localized strings)
---------------------------------------------------------------------
local function ToPattern(fmt, anchored)
    fmt = fmt:gsub("([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1")
    fmt = fmt:gsub("%%%%s", "(.+)"):gsub("%%%%d", "(%%d+)")
    return anchored and ("^" .. fmt .. "$") or fmt
end

local lootPatterns = {}
for _, name in ipairs({ "LOOT_ITEM_SELF_MULTIPLE", "LOOT_ITEM_PUSHED_SELF_MULTIPLE",
                        "LOOT_ITEM_SELF", "LOOT_ITEM_PUSHED_SELF" }) do
    if _G[name] then
        lootPatterns[#lootPatterns + 1] = { ToPattern(_G[name], true), name:find("MULTIPLE") ~= nil }
    end
end

local moneyPatterns = {}
for _, m in ipairs({ { "GOLD_AMOUNT", 10000 }, { "SILVER_AMOUNT", 100 }, { "COPPER_AMOUNT", 1 } }) do
    if _G[m[1]] then moneyPatterns[#moneyPatterns + 1] = { ToPattern(_G[m[1]], false), m[2] } end
end

local function ParseLoot(msg)
    for _, p in ipairs(lootPatterns) do
        local a, b = msg:match(p[1])
        if a then
            if p[2] then return a, tonumber(b) or 1 end
            return a, 1
        end
    end
end

local function ParseMoney(msg)
    local total = 0
    for _, p in ipairs(moneyPatterns) do
        local n = msg:match(p[1])
        if n then total = total + tonumber(n) * p[2] end
    end
    return total
end

---------------------------------------------------------------------
-- Session logic
---------------------------------------------------------------------
local HISTORY_MAX = 10
local histOffset = 0   -- scroll position of the History tab

local function Elapsed()
    if session.running and session.since then
        return session.elapsed + (GetTime() - session.since)
    end
    return session.elapsed
end

local function ItemsTotal()
    local total = 0
    for _, e in pairs(session.items) do
        local unit = UnitPrice(e.link)
        total = total + unit * e.count
    end
    return total
end

local function CurrentZone()
    local z = (GetRealZoneText and GetRealZoneText()) or (GetZoneText and GetZoneText())
    if type(z) ~= "string" or z == "" or (issecretvalue and issecretvalue(z)) then return nil end
    return z
end

local function HasData()
    return session.count > 0 or session.copper > 0 or session.quests > 0
end

local function Totals()
    local itemsValue = ItemsTotal()
    local total = itemsValue + session.copper + session.quests
    local el = Elapsed()
    local gph = el > 5 and (total / el * 3600) or 0
    return itemsValue, total, gph, el
end

-- Save the current session into history (skipped when nothing was looted).
-- Item value is snapshotted at this moment, because auction prices change.
local function Archive()
    if not HasData() then return end
    local itemsValue, total, gph, el = Totals()
    table.insert(db.history, 1, {
        ts = session.startedAt or time(), zone = session.zone, elapsed = el,
        copper = session.copper, quests = session.quests, itemsValue = itemsValue,
        count = session.count, total = total, gph = gph,
    })
    while #db.history > HISTORY_MAX do table.remove(db.history) end
    histOffset = 0
end

local function Start()
    if session.running then return end
    session.running, session.since = true, GetTime()
    session.startedAt = session.startedAt or time()
    session.zone = session.zone or CurrentZone()
end
local function Stop()
    if not session.running then return end
    session.elapsed = Elapsed()
    session.running, session.since = false, nil
end
local function Reset()
    Archive()
    session.running, session.since, session.elapsed = false, nil, 0
    session.copper, session.quests, session.count = 0, 0, 0
    session.startedAt, session.zone = nil, nil
    wipe(session.items); wipe(session.recent)
end

---------------------------------------------------------------------
-- Formatting
---------------------------------------------------------------------
local G, S, C = "|cffffd100g|r", "|cffc7c7cfs|r", "|cffeda55fc|r"

local function Commas(n)
    local str = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (str:gsub("^,", ""))
end

-- Full form, like the reference: "12g 34s 56c"
local function Money(c)
    c = floor(c or 0)
    local neg = c < 0
    if neg then c = -c end
    local g, sv, cp = floor(c / 10000), floor(c / 100) % 100, c % 100
    return (neg and "-" or "") .. Commas(g) .. G .. " " .. sv .. S .. " " .. cp .. C
end

-- Short form for lists: leading zero units are dropped
local function MoneyShort(c)
    c = floor(c or 0)
    local g, sv, cp = floor(c / 10000), floor(c / 100) % 100, c % 100
    if g > 0 then return Commas(g) .. G .. " " .. sv .. S .. " " .. cp .. C end
    if sv > 0 then return sv .. S .. " " .. cp .. C end
    return cp .. C
end

local function Clock(sec)
    sec = floor(sec or 0)
    return string.format("%d:%02d:%02d", floor(sec / 3600), floor(sec / 60) % 60, sec % 60)
end

---------------------------------------------------------------------
-- Main window
---------------------------------------------------------------------
local TOP, ROW_H, LINE_H, BOTTOM = 24, 16, 14, 32
local STAT_ROWS = {
    { "time",   "Time:" },
    { "items",  "Items looted:" },
    { "quests", "Gold quests:" },
    { "cash",   "Gold cash:" },
    { "value",  "Gold items:" },
    { "gph",    "Gold/hour:" },
    { "total",  "Gold total:" },
}
local BACKDROP = { bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
                   edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                   edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } }

local f = CreateFrame("Frame", "SessionTimerFrame", UIParent, "BackdropTemplate")
f:SetSize(260, 180)
f:SetMovable(true); f:EnableMouse(true); f:RegisterForDrag("LeftButton")
f:SetClampedToScreen(true)
f:SetResizable(true)
if f.SetResizeBounds then f:SetResizeBounds(250, 180, 600, 700)
elseif f.SetMinResize then f:SetMinResize(250, 180) end
f:SetBackdrop(BACKDROP)
f:SetBackdropColor(0, 0, 0, 0.8)

local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", 10, -8); title:SetText("SessionTimer")
local source = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
source:SetPoint("TOPRIGHT", -10, -9)

local values = {}
for i, def in ipairs(STAT_ROWS) do
    local y = -(TOP + (i - 1) * ROW_H)
    local label = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("TOPLEFT", 10, y); label:SetText(def[2])
    local val = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    val:SetPoint("TOPRIGHT", -10, y); val:SetJustifyH("RIGHT")
    values[def[1]] = val
end

local startBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
startBtn:SetSize(62, 20); startBtn:SetPoint("BOTTOMLEFT", 8, 8); startBtn:SetText("Start")
startBtn:SetScript("OnClick", function() if session.running then Stop() else Start() end end)

local resetBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
resetBtn:SetSize(52, 20); resetBtn:SetPoint("LEFT", startBtn, "RIGHT", 4, 0); resetBtn:SetText("Reset")
resetBtn:SetScript("OnClick", function() Reset() end)
resetBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Reset", 1, 1, 1)
    GameTooltip:AddLine("Saves this session to History, then starts fresh.", 1, 0.82, 0, true)
    GameTooltip:Show()
end)
resetBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

local grip = CreateFrame("Button", nil, f)
grip:SetSize(16, 16); grip:SetPoint("BOTTOMRIGHT", -3, 3)
grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
grip:SetScript("OnMouseDown", function() f:StartSizing("BOTTOMRIGHT") end)
grip:SetScript("OnMouseUp", function()
    f:StopMovingOrSizing()
    db.size = { floor(f:GetWidth() + 0.5), floor(f:GetHeight() + 0.5) }
end)

---------------------------------------------------------------------
-- Flyout panel (Recent / History)
---------------------------------------------------------------------
local FLY_HEAD, HIST_ROW_H, HIST_FOOT = 40, 32, 22

local flyout = CreateFrame("Frame", nil, f, "BackdropTemplate")
flyout:SetSize(260, 180)   -- kept equal to the main window by UpdateFlyoutSize()
flyout:SetBackdrop(BACKDROP)
flyout:SetBackdropColor(0, 0, 0, 0.8)
flyout:Hide()

-- the little edge tab that flips the panel out
local tab = CreateFrame("Button", nil, f)
tab:SetSize(14, 56)
local tabBg = tab:CreateTexture(nil, "BACKGROUND")
tabBg:SetAllPoints(); tabBg:SetColorTexture(0, 0, 0, 0.8)
local tabHl = tab:CreateTexture(nil, "HIGHLIGHT")
tabHl:SetAllPoints(); tabHl:SetColorTexture(1, 1, 1, 0.15)
local tabText = tab:CreateFontString(nil, "OVERLAY", "GameFontNormal")
tabText:SetPoint("CENTER")

local function FlyoutSide()
    local cx = f:GetCenter()
    local ux = UIParent:GetCenter()
    if cx and ux and cx > ux then return "LEFT" end   -- window on the right half: open leftwards
    return "RIGHT"
end

local function PositionFlyout()
    local side = FlyoutSide()
    tab:ClearAllPoints(); flyout:ClearAllPoints()
    if side == "RIGHT" then
        tab:SetPoint("LEFT", f, "RIGHT", 0, 0)
        flyout:SetPoint("TOPLEFT", f, "TOPRIGHT", 14, 0)
        tabText:SetText(db and db.flyout and "<" or ">")
    else
        tab:SetPoint("RIGHT", f, "LEFT", 0, 0)
        flyout:SetPoint("TOPRIGHT", f, "TOPLEFT", -14, 0)
        tabText:SetText(db and db.flyout and ">" or "<")
    end
end

local SelectTab, RefreshFlyout
local tabs = {}
local function MakeTab(key, text, x)
    local b = CreateFrame("Button", nil, flyout, "UIPanelButtonTemplate")
    b:SetSize(86, 22); b:SetPoint("TOPLEFT", x, -8); b:SetText(text)
    b:SetScript("OnClick", function() SelectTab(key) end)
    tabs[key] = b
end
MakeTab("recent", "Recent", 8)
MakeTab("history", "History", 98)

-- Recent tab: newest loot first
local recentLines = {}
local emptyRecent = flyout:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
emptyRecent:SetPoint("TOP", 0, -(FLY_HEAD + 8)); emptyRecent:SetText("Nothing looted yet this session.")

local function GetRecentLine(i)
    local l = recentLines[i]
    if l then return l end
    l = {}
    local y = -(FLY_HEAD + (i - 1) * LINE_H)
    l.value = flyout:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    l.value:SetPoint("TOPRIGHT", -10, y); l.value:SetJustifyH("RIGHT")
    l.text = flyout:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    l.text:SetPoint("TOPLEFT", 10, y); l.text:SetPoint("TOPRIGHT", l.value, "TOPLEFT", -6, 0)
    l.text:SetJustifyH("LEFT"); l.text:SetWordWrap(false)
    recentLines[i] = l
    return l
end

-- History tab: last HISTORY_MAX sessions
local histRows = {}
local emptyHist = flyout:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
emptyHist:SetPoint("TOP", 0, -(FLY_HEAD + 8)); emptyHist:SetWidth(220)
emptyHist:SetText("No saved sessions yet.\nPress Reset to save the current session here.")

local scrollHint = flyout:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
scrollHint:SetPoint("BOTTOM", 0, 8)

local function ShowHistoryTooltip(row)
    local h = row.entry
    if not h then return end
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:AddLine(date("%A %d %b %Y, %H:%M", h.ts), 1, 1, 1)
    if h.zone then GameTooltip:AddLine(h.zone, 1, 0.82, 0) end
    GameTooltip:AddDoubleLine("Duration", Clock(h.elapsed), 1, 0.82, 0, 1, 1, 1)
    GameTooltip:AddDoubleLine("Items looted", Commas(h.count), 1, 0.82, 0, 1, 1, 1)
    GameTooltip:AddDoubleLine("Gold quests", Money(h.quests), 1, 0.82, 0, 1, 1, 1)
    GameTooltip:AddDoubleLine("Gold cash", Money(h.copper), 1, 0.82, 0, 1, 1, 1)
    GameTooltip:AddDoubleLine("Gold items", Money(h.itemsValue), 1, 0.82, 0, 1, 1, 1)
    GameTooltip:AddDoubleLine("Gold/hour", Money(h.gph), 1, 0.82, 0, 1, 1, 1)
    GameTooltip:AddDoubleLine("Gold total", Money(h.total), 1, 0.82, 0, 1, 1, 1)
    GameTooltip:Show()
end

local function GetHistRow(i)
    local r = histRows[i]
    if r then return r end
    local row = CreateFrame("Button", nil, flyout)
    local y = -(FLY_HEAD + (i - 1) * HIST_ROW_H)
    row:SetPoint("TOPLEFT", 8, y); row:SetPoint("TOPRIGHT", -8, y); row:SetHeight(HIST_ROW_H - 2)
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(); hl:SetColorTexture(1, 1, 1, 0.08)
    row.dur = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.dur:SetPoint("TOPRIGHT", -2, -2)
    row.title = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.title:SetPoint("TOPLEFT", 2, -2); row.title:SetPoint("TOPRIGHT", row.dur, "TOPLEFT", -6, 0)
    row.title:SetJustifyH("LEFT"); row.title:SetWordWrap(false)
    row.gph = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.gph:SetPoint("TOPRIGHT", -2, -16); row.gph:SetJustifyH("RIGHT")
    row.total = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.total:SetPoint("TOPLEFT", 2, -16); row.total:SetPoint("TOPRIGHT", row.gph, "TOPLEFT", -6, 0)
    row.total:SetJustifyH("LEFT"); row.total:SetWordWrap(false)
    row:SetScript("OnEnter", ShowHistoryTooltip)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    histRows[i] = row
    return row
end

function RefreshFlyout()
    if not db or not flyout:IsShown() then return end
    local isRecent = db.tab ~= "history"
    if isRecent then tabs.recent:LockHighlight(); tabs.history:UnlockHighlight()
    else tabs.history:LockHighlight(); tabs.recent:UnlockHighlight() end

    -- recent loot, as many lines as fit
    local shown = 0
    if isRecent then
        local fit = floor((f:GetHeight() - FLY_HEAD - 8) / LINE_H)
        for i = 1, fit do
            local r = session.recent[#session.recent - i + 1]
            if not r then break end
            local l = GetRecentLine(i)
            l.text:SetText(r.count .. "x " .. r.link)
            l.value:SetText(MoneyShort(UnitPrice(r.link) * r.count))
            l.text:Show(); l.value:Show()
            shown = i
        end
    end
    for i = shown + 1, #recentLines do recentLines[i].text:Hide(); recentLines[i].value:Hide() end
    emptyRecent:SetShown(isRecent and shown == 0)

    -- saved sessions (scrollable: only as many rows as fit are shown)
    local n = 0
    scrollHint:Hide()
    if not isRecent then
        local total = #db.history
        local visible = math.max(1, floor((f:GetHeight() - FLY_HEAD - HIST_FOOT) / HIST_ROW_H))
        histOffset = math.max(0, math.min(histOffset, total - visible))
        for slot = 1, math.min(visible, total - histOffset) do
            local h = db.history[histOffset + slot]
            local row = GetHistRow(slot)
            row.entry = h
            row.title:SetText(date("%b %d %H:%M", h.ts) .. (h.zone and ("  " .. h.zone) or ""))
            row.dur:SetText(Clock(h.elapsed))
            row.total:SetText("Total " .. MoneyShort(h.total))
            row.gph:SetText(MoneyShort(h.gph) .. "/hr")
            row:Show()
            n = slot
        end
        if total > visible then
            scrollHint:SetText(string.format("Scroll for more  (%d-%d of %d)", histOffset + 1, histOffset + n, total))
            scrollHint:Show()
        end
    end
    for i = n + 1, #histRows do histRows[i]:Hide() end
    emptyHist:SetShown(not isRecent and n == 0)
end

function SelectTab(key)
    db.tab = key
    histOffset = 0
    RefreshFlyout()
end

flyout:EnableMouseWheel(true)
flyout:SetScript("OnMouseWheel", function(_, delta)
    if db and db.tab == "history" then
        histOffset = histOffset - delta   -- wheel down (delta -1) shows older sessions
        RefreshFlyout()                   -- clamped inside RefreshFlyout
    end
end)

-- the panel always has exactly the size of the main window
local function UpdateFlyoutSize()
    flyout:SetSize(f:GetWidth(), f:GetHeight())
    emptyHist:SetWidth(math.max(50, f:GetWidth() - 40))
end

---------------------------------------------------------------------
-- Refresh
---------------------------------------------------------------------
local function RefreshMain()
    startBtn:SetText(session.running and "Pause" or "Start")
    source:SetText(HasOE() and ("Oribos Exchange (" .. db.source .. ")") or "vendor prices only")
    local itemsValue, total, gph, el = Totals()
    values.time:SetText(Clock(el))
    values.items:SetText(Commas(session.count))
    values.quests:SetText(Money(session.quests))
    values.cash:SetText(Money(session.copper))
    values.value:SetText(Money(itemsValue))
    values.gph:SetText(Money(gph))
    values.total:SetText(Money(total))
end

local function Refresh()
    if not db then return end
    RefreshMain()
    RefreshFlyout()
end

local function SetFlyout(open, whichTab)
    if whichTab then db.tab = whichTab end
    db.flyout = open and true or false
    flyout:SetShown(db.flyout)
    PositionFlyout()
    UpdateFlyoutSize()
    Refresh()
end

tab:SetScript("OnClick", function() SetFlyout(not db.flyout) end)
tab:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
    GameTooltip:AddLine("Recent loot & session history", 1, 1, 1)
    GameTooltip:Show()
end)
tab:SetScript("OnLeave", function() GameTooltip:Hide() end)

f:SetScript("OnDragStart", f.StartMoving)
f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local p, _, rp, x, y = self:GetPoint()
    db.point = { p, "UIParent", rp, x, y }
    PositionFlyout()   -- re-pick the side if the window crossed the screen middle
end)
f:SetScript("OnUpdate", function(self, dt)
    self.t = (self.t or 0) + dt
    if self.t >= 1 then self.t = 0; Refresh() end
end)
f:SetScript("OnSizeChanged", function() UpdateFlyoutSize(); Refresh() end)

---------------------------------------------------------------------
-- Loot source filtering: mail never counts; optionally only loot from mobs/bosses counts
---------------------------------------------------------------------
local LOOT_GRACE = 2   -- seconds a loot chat line may arrive after the loot window closed
local MAIL_GRACE = 1   -- same for the mailbox
local lootState = { open = false, creature = false, closedAt = -100 }
local mailState = { open = false, closedAt = -100 }
-- MAIL_CLOSED no longer fires on modern clients (removed in 10.0); closing the mailbox is
-- reported by PLAYER_INTERACTION_MANAGER_FRAME_HIDE with this type instead.
local MAIL_INTERACTION = (Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.MailInfo) or 17

local function MailClosed()
    if mailState.open then mailState.open, mailState.closedAt = false, GetTime() end
end

-- Loot sources are GUIDs like "Creature-0-1234-0-5678-1234-0000A1B2C3"; the first part is the type.
-- Only a *known* non-creature source (GameObject, Item, ...) counts as "not a mob". If the source
-- can't be read (restricted or missing data) we allow it rather than silently counting nothing.
local function SourceIsCreature(guid)
    if type(guid) ~= "string" or (issecretvalue and issecretvalue(guid)) then return true end
    local kind = guid:match("^(%a+)%-")
    return kind == nil or kind == "Creature" or kind == "Vehicle"
end

local function WindowHasCreature()
    if not (GetNumLootItems and GetLootSourceInfo) then return true end
    local sawSource = false
    for slot = 1, (GetNumLootItems() or 0) do
        local info = { GetLootSourceInfo(slot) }   -- guid1, quantity1, guid2, quantity2, ...
        for i = 1, #info, 2 do
            sawSource = true
            if SourceIsCreature(info[i]) then return true end
        end
    end
    return not sawSource   -- nothing to inspect (already looted): assume it was a mob
end

local function BeginLoot()
    if not lootState.open then lootState.open, lootState.creature = true, false end
    if not lootState.creature and WindowHasCreature() then lootState.creature = true end
end

local function MailActive()
    if mailState.open or (MailFrame and MailFrame:IsShown()) then return true end
    return GetTime() - mailState.closedAt < MAIL_GRACE
end

-- Should a loot / money chat line right now be counted?
local function LootCounts()
    if MailActive() then return false end
    if not db.mobsOnly then return true end
    if lootState.open then return lootState.creature end
    return lootState.creature and (GetTime() - lootState.closedAt) < LOOT_GRACE
end

---------------------------------------------------------------------
-- Events
---------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("PLAYER_LOGOUT")
ev:RegisterEvent("CHAT_MSG_LOOT")
ev:RegisterEvent("CHAT_MSG_MONEY")
ev:RegisterEvent("QUEST_TURNED_IN")
for _, name in ipairs({ "LOOT_READY", "LOOT_OPENED", "LOOT_CLOSED", "MAIL_SHOW", "MAIL_CLOSED",
                        "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", "PLAYER_ENTERING_WORLD" }) do
    pcall(ev.RegisterEvent, ev, name)
end
ev:SetScript("OnEvent", function(_, event, arg1, ...)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON then return end
        SessionTimerDB = SessionTimerDB or {}
        db = SessionTimerDB
        -- migrate older saved layouts
        if db.sizes and not db.size then db.size = db.sizes.compact end
        db.sizes, db.showRecent, db.sources = nil, nil, nil
        for k, v in pairs(defaults) do
            if db[k] == nil then
                if type(v) == "table" then
                    local copy = {}
                    for a, b in pairs(v) do copy[a] = b end
                    v = copy
                end
                db[k] = v
            end
        end
        -- restore the unfinished session (reload / relog), paused
        local c = db.current
        if c then
            session.elapsed, session.copper = c.elapsed or 0, c.copper or 0
            session.quests, session.count = c.quests or 0, c.count or 0
            session.zone, session.startedAt = c.zone, c.startedAt
            session.items, session.recent = c.items or {}, c.recent or {}
            db.current = nil
        end
        local p = db.point
        f:ClearAllPoints(); f:SetPoint(p[1], _G[p[2]] or UIParent, p[3], p[4], p[5])
        f:SetSize(math.max(db.size[1], 250), db.size[2])
        f:SetShown(db.shown)
        SetFlyout(db.flyout)
    elseif event == "PLAYER_LOGOUT" then
        if not db then return end
        db.current = nil
        if HasData() or session.elapsed > 0 or session.running then
            db.current = {
                elapsed = Elapsed(), copper = session.copper, quests = session.quests,
                count = session.count, zone = session.zone, startedAt = session.startedAt,
                items = session.items, recent = session.recent,
            }
        end
    elseif event == "LOOT_READY" then
        lootState.open = false   -- a new loot window starts
        mailState.open = false   -- safety net: a missed close event must never block real loot
        BeginLoot()
    elseif event == "LOOT_OPENED" then
        BeginLoot()
    elseif event == "LOOT_CLOSED" then
        lootState.open, lootState.closedAt = false, GetTime()
    elseif event == "MAIL_SHOW" then
        mailState.open = true
    elseif event == "MAIL_CLOSED" then   -- older clients only
        MailClosed()
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
        if arg1 == MAIL_INTERACTION then MailClosed() end
    elseif event == "PLAYER_ENTERING_WORLD" then
        mailState.open = false   -- no mailbox survives a loading screen
    elseif not session.running then
        return
    elseif event == "QUEST_TURNED_IN" then
        local money = select(2, ...)   -- args: questID, xp, money
        if issecretvalue and issecretvalue(money) then return end
        if type(money) == "number" and money > 0 then session.quests = session.quests + money end
    elseif issecretvalue and issecretvalue(arg1) then
        return -- restricted client text; can't be parsed
    elseif (event == "CHAT_MSG_LOOT" or event == "CHAT_MSG_MONEY") and not LootCounts() then
        return -- not loot from a mob/boss (mail, gathering, quest reward, ...)
    elseif event == "CHAT_MSG_LOOT" then
        local link, count = ParseLoot(arg1)
        if not link then return end
        local id = link:match("item:(%d+)")
        if not id then return end
        local e = session.items[id]
        if not e then e = { link = link, count = 0 }; session.items[id] = e end
        e.count = e.count + count
        session.count = session.count + count
        local recent = session.recent
        recent[#recent + 1] = { link = link, count = count }
        if #recent > 100 then table.remove(recent, 1) end
    elseif event == "CHAT_MSG_MONEY" then
        session.copper = session.copper + ParseMoney(arg1)
    end
end)

---------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------
local function say(msg) print("|cffffd100SessionTimer:|r " .. msg) end

local function TogglePanel(which)
    if db.flyout and db.tab == which then SetFlyout(false) else SetFlyout(true, which) end
end

-- "/gr" is kept from the old name (GoldRush) so existing habits keep working
SLASH_SESSIONTIMER1, SLASH_SESSIONTIMER2, SLASH_SESSIONTIMER3 = "/sessiontimer", "/st", "/gr"
SlashCmdList.SESSIONTIMER = function(input)
    local cmd, rest = input:match("^(%S*)%s*(.-)$")
    cmd = cmd:lower()
    if cmd == "start" then Start(); say("started")
    elseif cmd == "stop" or cmd == "pause" then Stop(); say("paused")
    elseif cmd == "reset" then Reset(); say("session saved to history and reset")
    elseif cmd == "recent" then TogglePanel("recent")
    elseif cmd == "history" and rest:lower() == "clear" then
        wipe(db.history); Refresh(); say("history cleared")
    elseif cmd == "history" then TogglePanel("history")
    elseif cmd == "show" then db.shown = true; f:Show()
    elseif cmd == "hide" then db.shown = false; f:Hide()
    elseif cmd == "source" and (rest == "realm" or rest == "region") then
        db.source = rest; say("price source: OE " .. rest)
    elseif cmd == "sources" and (rest == "mobs" or rest == "any") then
        db.mobsOnly = (rest == "mobs")
        say(db.mobsOnly and "counting loot from mobs and bosses only (mail excluded)"
            or "counting all loot except mail")
    elseif cmd == "sources" then
        say("loot counted: " .. (db.mobsOnly and "mobs and bosses only" or "everything except mail")
            .. "  (change with /st sources mobs|any)")
    elseif cmd == "quality" and tonumber(rest) then
        db.minQuality = tonumber(rest)
        say("items below quality " .. rest .. " use vendor price (0 poor, 1 common, 2 uncommon ...)")
    elseif cmd == "oe" then
        -- Debug: dump what Oribos Exchange returns so the connection can be verified.
        if not HasOE() then say("OEMarketInfo not found. Is Oribos Exchange installed and enabled?") return end
        local item = tonumber(rest) or rest
        if item == "" then say("usage: /st oe <itemID or item link>") return end
        local t = {}
        local ok, err = pcall(_G.OEMarketInfo, item, t)
        say("OEMarketInfo ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
        for k, v in pairs(t) do say("  " .. tostring(k) .. " = " .. tostring(v)) end
    else
        say("/st start | stop | reset | show | hide | recent | history [clear] | source realm|region | sources mobs|any | quality <0-5> | oe <item>")
    end
end
