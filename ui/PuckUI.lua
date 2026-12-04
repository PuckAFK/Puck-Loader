--[[
    PuckUI v3.8.1 - Multi-Executor Config Compatibility
    Shared PuckAFK game-script UI.

    v3.7.1 change: dragging via the title bar now clamps live to the
    viewport (same margin math as ClampToViewport), so the window can
    no longer be dragged partially or fully off any screen edge.

    v3.7.2 change: shrinking/resizing the game window (ViewportSize or
    CurrentCamera change) now re-clamps the window into the new bounds.

    v3.7.3 change: viewport resize handling now waits across multiple render
    frames and clamps from Main.AbsolutePosition / Main.AbsoluteSize after the
    responsive layout has actually settled. This fixes fullscreen -> small
    window resizing where Roblox reports intermediate/stale dimensions.

    v3.8.0 change: adds a lightweight motion system for minimize/restore,
    tab switching, UI visibility, toggles, dropdowns, and interaction feedback.
    Motion stays intentionally fast so the interface feels responsive rather
    than decorative or sluggish.

    Combined from both supplied PuckUI variants:
      - Uses the fuller v2.2 control/API implementation as the functional base
      - Uses the tighter v3.0 "Exact Replica" palette and visual treatment
      - Keeps notifications, close/minimize, labels, paragraphs, dividers,
        inputs, refreshable dropdowns, setters/getters, and touch support
      - Keeps the compact dark/floral Aztup-style presentation
]]

local Players = game:GetService("Players")
local CoreGui = game:GetService("CoreGui")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local TextService = game:GetService("TextService")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer

local PuckUI = {
    Version = "3.8.4-config-dev",
    Flags = {},
    Window = nil,
}

local Theme = {
    -- v3 "Exact Replica" palette
    Main = Color3.fromRGB(12, 12, 12),
    Top = Color3.fromRGB(12, 12, 12),
    Tab = Color3.fromRGB(12, 12, 12),
    Section = Color3.fromRGB(18, 18, 18),
    SectionInner = Color3.fromRGB(18, 18, 18),
    Element = Color3.fromRGB(24, 24, 24),
    ElementHover = Color3.fromRGB(32, 32, 32),
    Border = Color3.fromRGB(45, 45, 45),
    BorderDark = Color3.fromRGB(5, 5, 5),
    Text = Color3.fromRGB(170, 170, 170),
    DimText = Color3.fromRGB(100, 100, 100),
    BrightText = Color3.fromRGB(230, 230, 230),
    Accent = Color3.fromRGB(0, 95, 255),

    -- Kept from the fuller build for APIs/notifications that use semantic colors.
    Danger = Color3.fromRGB(180, 58, 64),
    Success = Color3.fromRGB(48, 145, 78),
}

PuckUI.Theme = Theme

-- One keybind state shared by every PuckAFK UI loaded in this Roblox session.
-- Changing it from any script's Settings tab immediately updates every other
-- currently-loaded PuckUI window as well.
local function getSharedEnvironment()
    if type(getgenv) == "function" then
        local ok, env = pcall(getgenv)
        if ok and type(env) == "table" then
            return env
        end
    end

    return _G
end

local SharedEnvironment = getSharedEnvironment()
SharedEnvironment.__PUCKAFK_UI_SHARED_STATE =
    SharedEnvironment.__PUCKAFK_UI_SHARED_STATE
    or {
        ToggleKeyName = "K",
        Windows = setmetatable({}, {__mode = "k"}),
        CapturingWindow = nil,
        CapturingControl = nil,
        SuppressToggleUntil = 0,
        LayoutMode = "Auto",
        UIScalePercent = 100,
    }

local SharedUIState = SharedEnvironment.__PUCKAFK_UI_SHARED_STATE
SharedUIState.ToggleKeyName = SharedUIState.ToggleKeyName or "K"
SharedUIState.Windows = SharedUIState.Windows or setmetatable({}, {__mode = "k"})
SharedUIState.SuppressToggleUntil = SharedUIState.SuppressToggleUntil or 0
SharedUIState.LayoutMode = tostring(SharedUIState.LayoutMode or "Auto")
SharedUIState.UIScalePercent = math.clamp(tonumber(SharedUIState.UIScalePercent) or 100, 75, 125)

-- Shared persistent-config defaults used by every PuckAFK UI.
-- The Hub can override these values in getgenv() before a game script starts,
-- but direct script execution gets the same defaults.
SharedEnvironment.__PUCKAFK_CONFIG_SHARED_STATE =
    SharedEnvironment.__PUCKAFK_CONFIG_SHARED_STATE
    or {
        Root = "PuckAFK/Configs",
        AutoSaveDefault = true,
        AutoLoadDefault = true,
    }

local SharedConfigState = SharedEnvironment.__PUCKAFK_CONFIG_SHARED_STATE
SharedConfigState.Root = tostring(SharedConfigState.Root or "PuckAFK/Configs")
if SharedConfigState.AutoSaveDefault == nil then
    SharedConfigState.AutoSaveDefault = true
end
if SharedConfigState.AutoLoadDefault == nil then
    SharedConfigState.AutoLoadDefault = true
end

-- Resolve filesystem APIs in both injected global and executor shared environments.
-- Madium / Real / Potassium and macOS executors expose different scope layouts.
-- Keep the existing nested->flat config path fallback below this lookup.
local function fileFunction(name, direct)
    if type(direct) == "function" then return direct end
    for _, root in ipairs({SharedEnvironment, _G}) do
        if type(root) == "table" then
            local ok, value = pcall(rawget, root, name)
            if ok and type(value) == "function" then return value end
        end
    end
    local ok, threadEnv = pcall(function() return getfenv(0) end)
    if ok and type(threadEnv) == "table" then
        local available, value = pcall(rawget, threadEnv, name)
        if available and type(value) == "function" then return value end
    end
end
local FileAPI = {
    Write = fileFunction("writefile", writefile),
    Read = fileFunction("readfile", readfile),
    IsFile = fileFunction("isfile", isfile),
    MakeFolder = fileFunction("makefolder", makefolder),
    ListFiles = fileFunction("listfiles", listfiles),
    DeleteFile = fileFunction("delfile", delfile),
}

local function sanitizeFileComponent(value, fallback)
    local text = tostring(value or "")
    text = text:gsub("[^%w%-%._ ]", "_")
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    text = text:gsub("%s+", "_")
    text = text:gsub("_+", "_")

    if text == "" then
        text = tostring(fallback or "default")
    end

    return text:sub(1, 80)
end

-- Recover configuration support when some executor filesystem primitives are missing.
-- Old nested paths stay primary; flat root-level files are the fallback.
local rawRead, rawWrite, rawDelete = FileAPI.Read, FileAPI.Write, FileAPI.DeleteFile
local rawIsFile = FileAPI.IsFile
local function flatConfigPath(path)
    return "PuckAFK_Config_" .. tostring(path):gsub("[^%w%._%-]", "_")
end
if rawRead then
    FileAPI.Read = function(path)
        local ok, result = pcall(rawRead, path)
        if ok and type(result) == "string" then return result end
        ok, result = pcall(rawRead, flatConfigPath(path))
        if ok and type(result) == "string" then return result end
        error("Cannot read config " .. tostring(path))
    end
end
FileAPI.IsFile = function(path)
    if not FileAPI.Read then return false end
    local ok, data = pcall(FileAPI.Read, path)
    return ok and type(data) == "string"
end
if rawWrite then
    FileAPI.Write = function(path, contents)
        if type(contents) ~= "string" or not rawRead then
            error("Config data cannot be saved and verified")
        end
        for _, candidate in ipairs({path, flatConfigPath(path)}) do
            if pcall(rawWrite, candidate, contents) then
                local ok, check = pcall(rawRead, candidate)
                if ok and check == contents then return true end
            end
        end
        error("File save verification failed on both paths")
    end
end
if rawDelete and rawRead then
    FileAPI.DeleteFile = function(path)
        local deleted = false
        for _, candidate in ipairs({path, flatConfigPath(path)}) do
            if pcall(rawRead, candidate) then
                local ok = pcall(rawDelete, candidate)
                if not ok or pcall(rawRead, candidate) then
                    error("Cannot delete config " .. candidate)
                end
                deleted = true
            end
        end
        if not deleted then error("Config not found") end
        return true
    end
end
SharedEnvironment.__PUCKAFK_CONFIG_MEMORY_V2 =
    SharedEnvironment.__PUCKAFK_CONFIG_MEMORY_V2 or {}
local MemoryConfigStore = SharedEnvironment.__PUCKAFK_CONFIG_MEMORY_V2

local function ensureFolderPath(path)
    if not FileAPI.MakeFolder then
        return false
    end

    local current = ""
    for part in tostring(path):gmatch("[^/\\]+") do
        current = current == "" and part or (current .. "/" .. part)
        pcall(FileAPI.MakeFolder, current)
    end

    return true
end

local function jsonDecode(text)
    if type(text) ~= "string" or text == "" then
        return nil
    end

    local ok, value = pcall(function()
        return HttpService:JSONDecode(text)
    end)

    return ok and value or nil
end

local function jsonEncode(value)
    local ok, text = pcall(function()
        return HttpService:JSONEncode(value)
    end)

    return ok and text or nil
end

local ConfigRecovery=(function()
-- PuckUI configuration recovery core. Pure Lua; no game or executor dependencies.
local R = {}
local function finite(v)
    return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge
end
local function scalar(v)
    return type(v) == 'boolean' or type(v) == 'string' or finite(v)
end
function R.copy(values)
    local out = {}
    if type(values) == 'table' then
        for k,v in pairs(values) do
            if type(k) == 'string' then
                if type(v)=='table' and #v==1 and scalar(v[1]) then v=v[1] end
                if scalar(v) then out[k] = v end
            end
        end
    end
    return out
end
function R.name(v, fallback)
    if type(v) ~= 'string' then return fallback or 'default' end
    local n = v:gsub('[^%w%-%._ ]','_'):gsub('^%s+',''):gsub('%s+$',''):gsub('%s+','_'):gsub('_+','_'):sub(1,80)
    if n == '' or n == '.' or n == '..' or n:lower() == '_meta' or n:lower() == '_ui_layout' then return fallback or 'default' end
    return n
end
function R.profile(data, id, aliases)
    if type(data) ~= 'table' or type(data.Values) ~= 'table' then return nil end
    if data.Version ~= nil and data.Version ~= 1 and data.Version ~= 2 then return nil end
    if data.ConfigId ~= nil and data.ConfigId ~= id then
        if not (type(aliases) == 'table' and aliases[data.ConfigId] == true) then return nil end
    end
    local out = {Version=2,ConfigId=id,Values=R.copy(data.Values),Revision=0}
    if finite(data.Revision) and data.Revision >= 0 and data.Revision <= 9007199254740990 then out.Revision=math.floor(data.Revision) end
    if type(data.Profile)=='string' then out.Profile=data.Profile end
    return out
end
function R.meta(data)
    if type(data) ~= 'table' then return nil end
    if data.Version ~= nil and data.Version ~= 1 and data.Version ~= 2 then return nil end
    if type(data.Selected)~='string' and type(data.AutoSave)~='boolean' and type(data.AutoLoad)~='boolean' and type(data.Profiles)~='table' then return nil end
    local out={Version=2,Profiles={},Revision=0}
    if type(data.Selected)=='string' then out.Selected=R.name(data.Selected) end
    if type(data.AutoSave)=='boolean' then out.AutoSave=data.AutoSave end
    if type(data.AutoLoad)=='boolean' then out.AutoLoad=data.AutoLoad end
    if finite(data.Revision) and data.Revision>=0 and data.Revision<=9007199254740990 then out.Revision=math.floor(data.Revision) end
    if type(data.Profiles)=='table' then
        local seen={}
        for _,v in ipairs(data.Profiles) do
            if type(v)=='string' then local n=R.name(v);if not seen[n] then seen[n]=true;out.Profiles[#out.Profiles+1]=n end end
        end
    end
    return out
end
function R.validate(value, default, definition)
    definition=definition or {}
    if type(definition.Options)=='table' then
        if type(value)=='table' then value=value[1] end
        for _,v in ipairs(definition.Options) do if scalar(v) and value==v then return v,true end end
        return default,false
    end
    if type(default)=='boolean' then
        if type(value)=='boolean' then return value,true end
        if value=='true' then return true,true end
        if value=='false' then return false,true end
    elseif type(default)=='number' then
        local n=tonumber(value)
        if finite(n) then
            local lo=tonumber(definition.Range and definition.Range[1] or definition.Min)
            local hi=tonumber(definition.Range and definition.Range[2] or definition.Max)
            local inc=tonumber(definition.Increment)
            if finite(lo) then n=math.max(lo,n) end
            if finite(hi) then n=math.min(hi,n) end
            if finite(inc) and inc>0 then n=math.floor(n/inc+0.5)*inc end
            if finite(lo) then n=math.max(lo,n) end
            if finite(hi) then n=math.min(hi,n) end
            return n,true
        end
    elseif type(default)=='string' and type(value)=='string' then
        return value,true
    elseif default==nil and scalar(value) then
        return value,true
    end
    return default,false
end
-- Migrate only when both the old key and current key are unambiguous.
function R.resolve(values, key, currentKeys, aliases)
    if values[key]~=nil then return values[key],key end
    local match=nil
    for _,alias in ipairs(aliases or {}) do
        if values[alias]~=nil then
            if match and match~=alias then return nil end
            match=alias
        end
    end
    if match then return values[match],match end
    local suffix=key:match('^[^.]+%.(.+)$')
    if not suffix then return nil end
    local count=0
    for k in pairs(currentKeys) do
        if k:match('^[^.]+%.(.+)$')==suffix then count=count+1 end
    end
    if count~=1 then return nil end
    for k in pairs(values) do
        if k:match('^[^.]+%.(.+)$')==suffix then
            if match then return nil end
            match=k
        end
    end
    if match then return values[match],match end
end
function R.merge(oldValues,newValues)
    local out=R.copy(oldValues)
    for k,v in pairs(R.copy(newValues)) do out[k]=v end
    return out
end
-- Read primary and flat independently. A newer verified revision wins; ties
-- prefer primary, then flat. Backups only win if no valid primary exists.
function R.read(read,decode,paths,validate)
    local best,source,raw,bestRank
    local damaged={}
    for _,path in ipairs(paths) do
        local ok,body=pcall(read,path)
        if ok and type(body)=='string' then
            local parsedOk,data=pcall(decode,body)
            local validOK,valid=false,nil
            if parsedOk then validOK,valid=pcall(validate,data) end
            if validOK and type(valid)=='table' then
                if not finite(valid.Revision) or valid.Revision<0 then valid.Revision=0 end
                local rank=path:sub(-4)=='.bak' and 0 or 1
                if not best or rank>bestRank or (rank==bestRank and valid.Revision>best.Revision) then
                    best,source,raw,bestRank=valid,path,body,rank
                end
            else damaged[#damaged+1]=path end
        end
    end
    return best,source,raw,damaged
end
-- Never replace an existing target unless its original bytes are preserved.
-- All writes are read back; a failed backup prevents the destructive write.
function R.write(read,write,path,body,decode,validate,exists,preserveOriginal)
    local decoded,newData=pcall(decode,body)
    local newOK,newValid=false,nil
    if decoded then newOK,newValid=pcall(validate,newData) end
    if not newOK or type(newValid)~='table' then return false,'Invalid new payload' end
    local function verified(target,text)
        local ok,result=pcall(write,target,text)
        if not ok or result==false then return false end
        local readOK,actual=pcall(read,target)
        return readOK and actual==text
    end
    local ok,old=pcall(read,path)
    if not ok or type(old)~='string' then
        if exists then
            local checked,present=pcall(exists,path)
            if not checked or present then return false,'Existing file could not be read safely' end
        end
    elseif old~=body then
        local parsed,data=pcall(decode,old)
        local checked,good=false,nil
        if parsed then checked,good=pcall(validate,data) end
        if not checked or type(good)~='table' then good=nil end
        local backup=path..(good and '.bak' or '.legacy')
        local found,prior=pcall(read,backup)
        if not good and found and type(prior)=='string' and prior~=old then
            return false,'Original damaged file already preserved; explicit recovery needed'
        end
        if good and preserveOriginal then
            local legacyOK,legacy=pcall(read,path..'.legacy')
            if not legacyOK or type(legacy)~='string' then
                if not verified(path..'.legacy',old) then return false,'Could not preserve legacy original' end
            end
        end
        local keepBackup=false
        if good and found and type(prior)=='string' then
            local priorOK,priorData=pcall(decode,prior)
            local validated,previous=false,nil
            if priorOK then validated,previous=pcall(validate,priorData) end
            keepBackup=validated and type(previous)=='table' and (tonumber(previous.Revision) or 0)>(tonumber(good.Revision) or 0)
        end
        if not keepBackup and prior~=old and not verified(backup,old) then return false,'Could not preserve original' end
    end
    if not verified(path,body) then return false,'Write verification failed' end
    return true
end
return R
end)()

local function normalizeLayoutMode(value)
    local text = tostring(value or "Auto")
    local lowered = string.lower(text)
    if lowered == "phone" or lowered == "mobile" then
        return "Phone"
    elseif lowered == "desktop" or lowered == "pc" then
        return "Desktop"
    end
    return "Auto"
end

local function getViewportSize()
    local camera = workspace.CurrentCamera
    local viewport = camera and camera.ViewportSize or Vector2.new(1280, 720)
    if viewport.X < 1 or viewport.Y < 1 then
        return Vector2.new(1280, 720)
    end
    return viewport
end

local function resolveLayoutMode(mode, viewport)
    mode = normalizeLayoutMode(mode)
    if mode ~= "Auto" then
        return mode
    end

    viewport = viewport or getViewportSize()
    local smallViewport = viewport.X < 760 or viewport.Y < 500
    local touchPhone = UserInputService.TouchEnabled
        and math.min(viewport.X, viewport.Y) <= 720

    return (smallViewport or touchPhone) and "Phone" or "Desktop"
end

local UI_PREFS_PATH = SharedConfigState.Root .. "/_ui_layout.json"

local function loadSharedUIPreferences()
    if not FileAPI.Read or not FileAPI.IsFile then
        return
    end

    local okExists, exists = pcall(FileAPI.IsFile, UI_PREFS_PATH)
    if not okExists or not exists then
        return
    end

    local okRead, text = pcall(FileAPI.Read, UI_PREFS_PATH)
    if not okRead then
        return
    end

    local data = jsonDecode(text)
    if type(data) ~= "table" then
        return
    end

    SharedUIState.LayoutMode = normalizeLayoutMode(data.LayoutMode or SharedUIState.LayoutMode)
    SharedUIState.UIScalePercent = math.clamp(
        tonumber(data.UIScalePercent) or SharedUIState.UIScalePercent or 100,
        75,
        125
    )
end

local function saveSharedUIPreferences()
    if not FileAPI.Write or not FileAPI.Read then return false end

    ensureFolderPath(SharedConfigState.Root)
    local encoded = jsonEncode({
        Version = 1,
        LayoutMode = normalizeLayoutMode(SharedUIState.LayoutMode),
        UIScalePercent = math.clamp(tonumber(SharedUIState.UIScalePercent) or 100, 75, 125),
    })

    return encoded ~= nil and pcall(FileAPI.Write, UI_PREFS_PATH, encoded)
end

loadSharedUIPreferences()

local function create(className, properties)
    local object = Instance.new(className)
    for key, value in pairs(properties or {}) do
        object[key] = value
    end
    return object
end

local function tween(object, duration, properties)
    local animation = TweenService:Create(
        object,
        TweenInfo.new(duration or 0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
        properties
    )
    animation:Play()
    return animation
end

-- Shared motion timings. These are deliberately short: enough to communicate
-- state changes without making frequent UI actions feel delayed.
local Motion = {
    Hover = 0.08,
    Press = 0.07,
    Toggle = 0.11,
    Popup = 0.12,
    Tab = 0.16,
    Window = 0.19,
    Visibility = 0.14,
}

local function motionTween(object, duration, style, direction, properties)
    if not object or not object.Parent then
        return nil
    end

    local animation = TweenService:Create(
        object,
        TweenInfo.new(
            duration or Motion.Tab,
            style or Enum.EasingStyle.Quart,
            direction or Enum.EasingDirection.Out
        ),
        properties
    )
    animation:Play()
    return animation
end

local function codeLabel(parent, text, size, color, zIndex)
    return create("TextLabel", {
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Text = tostring(text or ""),
        TextColor3 = color or Theme.Text,
        TextSize = size or 12,
        Font = Enum.Font.Code,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Center,
        ZIndex = zIndex or 4,
        Parent = parent,
    })
end

local function getGuiParent(screenGui)
    -- Prefer PlayerGui. Some executor/plugin environments allow the initial
    -- load thread to touch CoreGui/gethui(), but later task.spawn callbacks run
    -- with a lower capability and then fail when updating those descendants.
    -- PlayerGui keeps every UI instance accessible from normal game threads.
    local playerGui = LocalPlayer and LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if not playerGui and LocalPlayer then
        playerGui = LocalPlayer:WaitForChild("PlayerGui", 10)
    end

    if playerGui then
        local ok = pcall(function()
            screenGui.Parent = playerGui
        end)
        if ok and screenGui.Parent == playerGui then
            return playerGui
        end
    end

    -- Compatibility fallback only when PlayerGui is genuinely unavailable.
    if type(gethui) == "function" then
        local ok, target = pcall(gethui)
        if ok and target then
            local parented = pcall(function()
                screenGui.Parent = target
            end)
            if parented then
                return target
            end
        end
    end

    return nil
end

local function normalizeDropdownValue(value)
    if type(value) == "table" then
        return value[1]
    end
    return value
end

local function safeCallback(callback, ...)
    if type(callback) == "function" then
        task.spawn(callback, ...)
    end
end

-- Runtime-safe property update for live labels/paragraphs. This is intentionally
-- used by public Set() methods because they are often called from farm worker
-- threads long after the UI was created.
local function safeSet(instance, property, value)
    if not instance then
        return false
    end

    local ok = pcall(function()
        instance[property] = value
    end)
    return ok
end

local function setHover(button, normal, hover)
    local hovering = false

    button.MouseEnter:Connect(function()
        hovering = true
        if button.Parent then
            tween(button, Motion.Hover, {BackgroundColor3 = hover})
        end
    end)

    button.MouseLeave:Connect(function()
        hovering = false
        if button.Parent then
            tween(button, Motion.Hover, {BackgroundColor3 = normal})
        end
    end)

    button.MouseButton1Down:Connect(function()
        if button.Parent then
            motionTween(
                button,
                Motion.Press,
                Enum.EasingStyle.Quad,
                Enum.EasingDirection.Out,
                {BackgroundTransparency = math.min(0.12, button.BackgroundTransparency + 0.08)}
            )
        end
    end)

    button.MouseButton1Up:Connect(function()
        if button.Parent then
            motionTween(
                button,
                Motion.Press,
                Enum.EasingStyle.Quad,
                Enum.EasingDirection.Out,
                {BackgroundTransparency = 0}
            )
            tween(button, Motion.Hover, {BackgroundColor3 = hovering and hover or normal})
        end
    end)
end

local function getCurrentSection(tab)
    if tab._currentSection then
        return tab._currentSection
    end
    return tab:CreateSection("Main")
end

function PuckUI:SetAccent(color)
    if typeof(color) ~= "Color3" then
        return
    end

    Theme.Accent = color

    local window = self.Window
    if not window then
        return
    end

    for _, object in ipairs(window.AccentObjects or {}) do
        if object and object.Parent then
            if object:IsA("TextLabel") or object:IsA("TextButton") then
                object.TextColor3 = color
            elseif object:IsA("ImageLabel") or object:IsA("ImageButton") then
                object.ImageColor3 = color
            elseif object:IsA("GuiObject") then
                object.BackgroundColor3 = color
            end
        end
    end

    if window.CurrentTab and window.CurrentTab.Highlight then
        window.CurrentTab.Highlight.BackgroundColor3 = color
    end
end

function PuckUI:Notify(data)
    local window = self.Window
    if not window or not window.ScreenGui or not window.ScreenGui.Parent then
        return
    end

    data = data or {}

    local viewport = getViewportSize()
    local phoneLayout = resolveLayoutMode(SharedUIState.LayoutMode, viewport) == "Phone"
    local toastWidth = math.min(phoneLayout and 330 or 280, math.max(220, viewport.X - 24))
    local toastHeight = phoneLayout and 64 or 56

    local toast = create("Frame", {
        Size = UDim2.fromOffset(toastWidth, toastHeight),
        BackgroundColor3 = Theme.Section,
        BorderColor3 = Theme.Border,
        BorderSizePixel = 1,
        ZIndex = 700,
        Parent = window.NotificationHolder,
    })

    create("Frame", {
        Position = UDim2.fromOffset(1, 1),
        Size = UDim2.new(1, -2, 1, -2),
        BackgroundTransparency = 1,
        BorderColor3 = Theme.BorderDark,
        BorderSizePixel = 1,
        ZIndex = 701,
        Parent = toast,
    })

    local accent = create("Frame", {
        Position = UDim2.fromOffset(4, 4),
        Size = UDim2.new(0, 2, 1, -8),
        BackgroundColor3 = Theme.Accent,
        BorderSizePixel = 0,
        ZIndex = 702,
        Parent = toast,
    })
    table.insert(window.AccentObjects, accent)

    local title = codeLabel(toast, data.Title or "PuckAFK", phoneLayout and 14 or 12, Theme.BrightText, 703)
    title.Position = UDim2.fromOffset(12, 5)
    title.Size = UDim2.new(1, -18, 0, phoneLayout and 21 or 18)

    local content = codeLabel(toast, data.Content or "", phoneLayout and 12 or 11, Theme.DimText, 703)
    content.Position = UDim2.fromOffset(12, phoneLayout and 27 or 22)
    content.Size = UDim2.new(1, -18, 0, phoneLayout and 31 or 28)
    content.TextWrapped = true
    content.TextYAlignment = Enum.TextYAlignment.Top

    toast.BackgroundTransparency = 1
    title.TextTransparency = 1
    content.TextTransparency = 1
    accent.BackgroundTransparency = 1

    tween(toast, 0.12, {BackgroundTransparency = 0})
    tween(title, 0.12, {TextTransparency = 0})
    tween(content, 0.12, {TextTransparency = 0})
    tween(accent, 0.12, {BackgroundTransparency = 0})

    task.delay(tonumber(data.Duration) or 3, function()
        if not toast.Parent then return end
        tween(toast, 0.12, {BackgroundTransparency = 1})
        tween(title, 0.12, {TextTransparency = 1})
        tween(content, 0.12, {TextTransparency = 1})
        tween(accent, 0.12, {BackgroundTransparency = 1})
        task.wait(0.14)
        if toast.Parent then
            toast:Destroy()
        end
    end)
end

function PuckUI:CreateWindow(settings)
    settings = settings or {}

    if self.Window and self.Window.ScreenGui then
        pcall(function()
            if self.Window.Destroy then self.Window:Destroy() else self.Window.ScreenGui:Destroy() end
        end)
    end

    local width = tonumber(settings.Width) or 480
    local height = tonumber(settings.Height) or 540
    width = math.max(320, width)
    height = math.max(320, height)

    local screen = create("ScreenGui", {
        Name = settings.GuiName or "PuckAFK_UI",
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        DisplayOrder = 10000,
    })
    getGuiParent(screen)

    -- Dedicated unscaled mover. Dragging changes ONLY this object's Position.
    -- The visible UI, UIScale, responsive sizing and shadow all live underneath
    -- it, so none of those systems can interfere with pointer coordinates.
    local mover = create("Frame", {
        Name = "WindowMover",
        AnchorPoint = Vector2.new(0, 0),
        Position = UDim2.fromOffset(0, 0),
        Size = UDim2.fromOffset(0, 0),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Active = false,
        ClipsDescendants = false,
        ZIndex = 1,
        Parent = screen,
    })

    local shadow = create("Frame", {
        Name = "Shadow",
        AnchorPoint = Vector2.new(0, 0),
        Position = UDim2.fromOffset(4, 4),
        Size = UDim2.fromOffset(width, height),
        BackgroundColor3 = Color3.fromRGB(0, 0, 0),
        BackgroundTransparency = 0.5,
        BorderSizePixel = 0,
        ZIndex = 1,
        Parent = mover,
    })

    local main = create("CanvasGroup", {
        Name = "Main",
        AnchorPoint = Vector2.new(0, 0),
        Position = UDim2.fromOffset(0, 0),
        Size = UDim2.fromOffset(width, height),
        BackgroundColor3 = Theme.Main,
        BorderColor3 = Theme.BorderDark,
        BorderSizePixel = 1,
        GroupTransparency = 0,
        Active = true,
        ClipsDescendants = true,
        ZIndex = 2,
        Parent = mover,
    })

    local mainScale = create("UIScale", {Scale = 1, Parent = main})
    local shadowScale = create("UIScale", {Scale = 1, Parent = shadow})

    -- Refined procedural rose / damask background.
    -- The whole pattern is faded as one group so overlapping petals never
    -- become harsh white blobs.
    local roseBackground = create("CanvasGroup", {
        Name = "RoseBackground",
        Size = UDim2.fromScale(1, 1),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ClipsDescendants = true,
        GroupTransparency = 0.68,
        ZIndex = 3,
        Parent = main,
    })

    local themeColor = Color3.fromRGB(255, 255, 255)

    local function softPart(parent, position, anchor, size, rotation, transparency, corner)
        local part = create("Frame", {
            AnchorPoint = anchor or Vector2.new(0.5, 0.5),
            Position = position,
            Size = size,
            Rotation = rotation or 0,
            BackgroundColor3 = themeColor,
            BackgroundTransparency = transparency or 0.82,
            BorderSizePixel = 0,
            ZIndex = 3,
            Parent = parent,
        })

        create("UICorner", {
            CornerRadius = UDim.new(corner or 1, 0),
            Parent = part,
        })

        return part
    end

    local function createPetal(parent, center, width, height, rotation, transparency)
        local petal = softPart(
            parent,
            center,
            Vector2.new(0.5, 1),
            UDim2.fromOffset(width, height),
            rotation,
            transparency,
            0.5
        )

        create("UIGradient", {
            Rotation = 90,
            Transparency = NumberSequence.new({
                NumberSequenceKeypoint.new(0, 0.18),
                NumberSequenceKeypoint.new(0.55, 0.42),
                NumberSequenceKeypoint.new(1, 0.78),
            }),
            Parent = petal,
        })

        return petal
    end

    local function createRose(centerX, centerY, scale, rotationOffset)
        local size = math.floor(82 * scale)
        local motif = create("Frame", {
            Name = "RoseMotif",
            AnchorPoint = Vector2.new(0.5, 0.5),
            Position = UDim2.fromOffset(centerX, centerY),
            Size = UDim2.fromOffset(size, size),
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            ZIndex = 3,
            Parent = roseBackground,
        })

        local center = UDim2.fromScale(0.5, 0.42)

        -- Broad outer petals.  These are intentionally narrow and highly
        -- transparent so the result reads as a damask rose, not a flower icon.
        for i = 0, 5 do
            createPetal(
                motif,
                center,
                math.max(5, math.floor(14 * scale)),
                math.max(10, math.floor(22 * scale)),
                (i * 60) + rotationOffset,
                0.76
            )
        end

        -- Inner petals, offset into the gaps.
        for i = 0, 4 do
            createPetal(
                motif,
                center,
                math.max(4, math.floor(10 * scale)),
                math.max(7, math.floor(15 * scale)),
                (i * 72) + 36 + rotationOffset,
                0.70
            )
        end

        -- Small soft centre rather than a bright solid dot.
        softPart(
            motif,
            center,
            Vector2.new(0.5, 0.5),
            UDim2.fromOffset(math.max(3, math.floor(5 * scale)), math.max(3, math.floor(5 * scale))),
            0,
            0.58,
            1
        )

        -- Curved-looking damask leaves made from thin rotated pills.
        local leafY = 0.60
        softPart(
            motif,
            UDim2.new(0.5, -5 * scale, leafY, 0),
            Vector2.new(1, 0.5),
            UDim2.fromOffset(math.max(8, math.floor(17 * scale)), math.max(2, math.floor(4 * scale))),
            -32 + rotationOffset * 0.15,
            0.78,
            1
        )
        softPart(
            motif,
            UDim2.new(0.5, 5 * scale, leafY + 0.035, 0),
            Vector2.new(0, 0.5),
            UDim2.fromOffset(math.max(8, math.floor(17 * scale)), math.max(2, math.floor(4 * scale))),
            32 + rotationOffset * 0.15,
            0.78,
            1
        )

        -- Very thin fading stem.
        local stem = create("Frame", {
            AnchorPoint = Vector2.new(0.5, 0),
            Position = UDim2.new(0.5, 0, 0.56, 0),
            Size = UDim2.fromOffset(1, math.max(10, math.floor(24 * scale))),
            BackgroundColor3 = themeColor,
            BackgroundTransparency = 0.74,
            BorderSizePixel = 0,
            ZIndex = 2,
            Parent = motif,
        })

        create("UIGradient", {
            Rotation = 90,
            Transparency = NumberSequence.new({
                NumberSequenceKeypoint.new(0, 0.10),
                NumberSequenceKeypoint.new(1, 1),
            }),
            Parent = stem,
        })
    end

    -- Wider, staggered spacing.  Centres stay inside the window so there are
    -- no ugly chopped flowers along the frame edges.
    local tileX = 138
    local tileY = 132
    local firstY = 88 -- keeps the title/tab/control area visually clean
    local row = 0

    for y = firstY, height - 34, tileY do
        local offset = (row % 2 == 0) and 0 or math.floor(tileX / 2)
        local column = 0

        for x = 50 + offset, width - 38, tileX do
            local scale = ((row + column) % 3 == 0) and 0.70 or 0.60
            local tilt = ((row + column) % 2 == 0) and -7 or 7
            createRose(x, y, scale, tilt)
            column += 1
        end

        row += 1
    end

    create("Frame", {
        Name = "InnerBorder",
        Position = UDim2.fromOffset(1, 1),
        Size = UDim2.new(1, -2, 1, -2),
        BackgroundTransparency = 1,
        BorderColor3 = Theme.Border,
        BorderSizePixel = 1,
        ZIndex = 4,
        Parent = main,
    })

    local titleBar = create("Frame", {
        Name = "TitleBar",
        Position = UDim2.fromOffset(2, 2),
        Size = UDim2.new(1, -4, 0, 24),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ZIndex = 8,
        Parent = main,
    })

    local titleLabel = codeLabel(titleBar, settings.Name or settings.Title or "Aztup Hub V3", 13, Theme.BrightText, 11)
    titleLabel.Position = UDim2.fromOffset(6, 0)
    titleLabel.Size = UDim2.new(1, -52, 1, 0)

    local close = create("TextButton", {
        Name = "Close",
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -2, 0, 2),
        Size = UDim2.fromOffset(18, 19),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        AutoButtonColor = false,
        Font = Enum.Font.Code,
        Text = "x",
        TextSize = 12,
        TextColor3 = Theme.DimText,
        ZIndex = 15,
        Parent = titleBar,
    })

    local minimize = create("TextButton", {
        Name = "Minimize",
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -20, 0, 2),
        Size = UDim2.fromOffset(18, 18),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        AutoButtonColor = false,
        Font = Enum.Font.Code,
        Text = "-",
        TextSize = 12,
        TextColor3 = Theme.DimText,
        ZIndex = 15,
        Parent = titleBar,
    })

    local dragHandle = create("TextButton", {
        Name = "DragHandle",
        Position = UDim2.fromOffset(0, 0),
        Size = UDim2.new(1, -42, 1, 0),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        AutoButtonColor = false,
        Text = "",
        Active = true,
        ZIndex = 14,
        Parent = titleBar,
    })

    local accentTop = create("Frame", {
        Name = "AccentTop",
        Position = UDim2.fromOffset(2, 26),
        Size = UDim2.new(1, -4, 0, 1),
        BackgroundColor3 = Theme.Accent,
        BorderSizePixel = 0,
        ZIndex = 9,
        Parent = main,
    })

    local tabBar = create("ScrollingFrame", {
        Name = "TabBar",
        Position = UDim2.fromOffset(2, 27),
        Size = UDim2.new(1, -4, 0, 22),
        BackgroundColor3 = Theme.Tab,
        -- Keep the tab strip opaque so the accent separator above it cannot
        -- visually bleed through the tab labels on phone / scaled layouts.
        BackgroundTransparency = 0,
        BorderSizePixel = 0,
        CanvasSize = UDim2.new(),
        AutomaticCanvasSize = Enum.AutomaticSize.X,
        ScrollingDirection = Enum.ScrollingDirection.X,
        ScrollBarThickness = 0,
        ElasticBehavior = Enum.ElasticBehavior.Never,
        ZIndex = 8,
        Parent = main,
    })

    local tabLayout = create("UIListLayout", {
        FillDirection = Enum.FillDirection.Horizontal,
        HorizontalAlignment = Enum.HorizontalAlignment.Left,
        VerticalAlignment = Enum.VerticalAlignment.Center,
        SortOrder = Enum.SortOrder.LayoutOrder,
        Padding = UDim.new(0, 12),
        Parent = tabBar,
    })

    -- Separator under the tab row. Keeping this separate from the active-tab
    -- highlight prevents the header from looking broken when only one tab exists.
    local tabSeparatorDark = create("Frame", {
        Name = "TabSeparatorDark",
        Position = UDim2.fromOffset(2, 49),
        Size = UDim2.new(1, -4, 0, 1),
        BackgroundColor3 = Theme.BorderDark,
        BorderSizePixel = 0,
        ZIndex = 8,
        Parent = main,
    })

    local tabSeparator = create("Frame", {
        Name = "TabSeparator",
        Position = UDim2.fromOffset(2, 50),
        Size = UDim2.new(1, -4, 0, 1),
        BackgroundColor3 = Theme.Border,
        BackgroundTransparency = 0.45,
        BorderSizePixel = 0,
        ZIndex = 8,
        Parent = main,
    })

    local columnsHost = create("Frame", {
        Name = "ColumnsHost",
        Position = UDim2.fromOffset(8, 57),
        Size = UDim2.new(1, -16, 1, -65),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ClipsDescendants = true,
        ZIndex = 4,
        Parent = main,
    })

    local popupLayer = create("Frame", {
        Name = "PopupLayer",
        Size = UDim2.fromScale(1, 1),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Active = false,
        ZIndex = 500,
        Parent = screen,
    })

    local notificationHolder = create("Frame", {
        Name = "Notifications",
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -10, 0, 10),
        Size = UDim2.fromOffset(290, 450),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ZIndex = 690,
        Parent = screen,
    })
    create("UIListLayout", {
        FillDirection = Enum.FillDirection.Vertical,
        HorizontalAlignment = Enum.HorizontalAlignment.Right,
        VerticalAlignment = Enum.VerticalAlignment.Top,
        SortOrder = Enum.SortOrder.LayoutOrder,
        Padding = UDim.new(0, 4),
        Parent = notificationHolder,
    })

    local window = {
        ScreenGui = screen,
        Mover = mover,
        Main = main,
        TitleBar = titleBar,
        TitleLabel = titleLabel,
        TabBar = tabBar,
        ColumnsHost = columnsHost,
        PopupLayer = popupLayer,
        NotificationHolder = notificationHolder,
        AccentObjects = {accentTop},
        Tabs = {},
        CurrentTab = nil,
        OpenPopup = nil,
        CloseCallback = nil,
        Minimized = false,
        Visible = true,
        UserPositioned = false,
        FullSize = UDim2.fromOffset(width, height),
        BaseWidth = width,
        BaseHeight = height,
        MainScale = mainScale,
        ShadowScale = shadowScale,
        LayoutMode = normalizeLayoutMode(SharedUIState.LayoutMode),
        ResolvedLayout = "Desktop",
        UIScalePercent = math.clamp(tonumber(SharedUIState.UIScalePercent) or 100, 75, 125),
        ToggleKeyName = tostring(SharedUIState.ToggleKeyName or "K"),
        ToggleKeyCode = Enum.KeyCode.K,
        KeybindDisplays = {},
        ResponsiveConnections = {},
        TabAnimationGeneration = 0,
        WindowAnimationGeneration = 0,
        VisibilityAnimationGeneration = 0,
        WindowAnimating = false,
    }

    local function updateResponsiveTextSizes(phoneLayout)
        local factor = phoneLayout and 1.12 or 1
        for _, object in ipairs(screen:GetDescendants()) do
            if object:IsA("TextLabel") or object:IsA("TextButton") or object:IsA("TextBox") then
                local base = object:GetAttribute("PuckBaseTextSize")
                if not base then
                    base = object.TextSize
                    object:SetAttribute("PuckBaseTextSize", base)
                end
                object.TextSize = math.max(9, math.floor(base * factor + 0.5))
            end
        end
    end

    local function updateResponsiveRows(phoneLayout)
        local factor = phoneLayout and 1.10 or 1
        for _, object in ipairs(screen:GetDescendants()) do
            if object:IsA("GuiObject") then
                local baseHeight = object:GetAttribute("PuckControlBaseHeight")
                if baseHeight then
                    object.Size = UDim2.new(1, 0, 0, math.floor(baseHeight * factor + 0.5))
                end
            end
        end
    end

    function window:_RenderedWindowSize(boundsMode)
        local scale = 1
        if self.MainScale then
            scale = math.max(0.01, tonumber(self.MainScale.Scale) or 1)
        end

        local baseWidth = math.max(1, tonumber(self.Main.Size.X.Offset) or self.BaseWidth or 1)
        local baseHeight = math.max(1, tonumber(self.Main.Size.Y.Offset) or self.BaseHeight or 1)
        if boundsMode == "Expanded" then
            baseWidth = math.max(1, tonumber(self.FullSize.X.Offset) or baseWidth)
            baseHeight = math.max(1, tonumber(self.FullSize.Y.Offset) or baseHeight)
        end

        return Vector2.new(baseWidth * scale, baseHeight * scale)
    end

    function window:Center()
        if not self.Mover or not self.Mover.Parent then
            return
        end

        self.UserPositioned = false
        local viewport = getViewportSize()
        local size = self:_RenderedWindowSize(self.Minimized and "Current" or "Expanded")
        self.Mover.AnchorPoint = Vector2.new(0, 0)
        self.Mover.Position = UDim2.fromOffset(
            math.floor((viewport.X - size.X) * 0.5 + 0.5),
            math.floor((viewport.Y - size.Y) * 0.5 + 0.5)
        )
    end

    function window:ClampToViewport(padding, boundsMode)
        if not self.Mover or not self.Mover.Parent then
            return
        end
        if not self.UserPositioned then
            self:Center()
            return
        end

        -- Clamp the unscaled mover only. Main/Shadow positions never change.
        local viewport = getViewportSize()
        local margin = math.max(4, tonumber(padding) or 6)
        local size = self:_RenderedWindowSize(boundsMode)
        local pos = self.Mover.Position
        local x = viewport.X * pos.X.Scale + pos.X.Offset
        local y = viewport.Y * pos.Y.Scale + pos.Y.Offset
        local maxX = math.max(margin, viewport.X - size.X - margin)
        local maxY = math.max(margin, viewport.Y - size.Y - margin)
        local nx = math.clamp(x, margin, maxX)
        local ny = math.clamp(y, margin, maxY)

        if math.abs(nx - x) < 0.01 and math.abs(ny - y) < 0.01 then
            return
        end

        self.Mover.Position = UDim2.fromOffset(nx, ny)
    end

    -- Clamp from Roblox's ACTUAL rendered rectangle. This is used after a
    -- viewport resize has had time to settle, avoiding stale UIScale/layout math.
    function window:ClampRenderedToViewport(padding)
        if not self.Mover or not self.Mover.Parent or not self.Main or not self.Main.Parent then
            return
        end
        if not self.UserPositioned then
            self:Center()
            return
        end

        local viewport = getViewportSize()
        local margin = math.max(4, tonumber(padding) or 6)
        local topLeft = self.Main.AbsolutePosition
        local size = self.Main.AbsoluteSize
        local right = topLeft.X + size.X
        local bottom = topLeft.Y + size.Y
        local dx, dy = 0, 0

        if size.X + (margin * 2) <= viewport.X then
            if topLeft.X < margin then
                dx = margin - topLeft.X
            elseif right > viewport.X - margin then
                dx = (viewport.X - margin) - right
            end
        else
            -- Responsive fitting should normally prevent this, but if Roblox is
            -- still settling an intermediate oversized frame, keep its left edge
            -- reachable until the next settle pass shrinks it correctly.
            dx = margin - topLeft.X
        end

        if size.Y + (margin * 2) <= viewport.Y then
            if topLeft.Y < margin then
                dy = margin - topLeft.Y
            elseif bottom > viewport.Y - margin then
                dy = (viewport.Y - margin) - bottom
            end
        else
            dy = margin - topLeft.Y
        end

        if math.abs(dx) < 0.01 and math.abs(dy) < 0.01 then
            return
        end

        local pos = self.Mover.Position
        self.Mover.Position = UDim2.new(
            pos.X.Scale,
            pos.X.Offset + dx,
            pos.Y.Scale,
            pos.Y.Offset + dy
        )
    end

    function window:ApplyResponsiveLayout()
        if not self.ScreenGui or not self.ScreenGui.Parent then
            return
        end

        local viewport = getViewportSize()
        local requestedMode = normalizeLayoutMode(SharedUIState.LayoutMode)
        local resolved = resolveLayoutMode(requestedMode, viewport)
        local phoneLayout = resolved == "Phone"
        local scalePercent = math.clamp(tonumber(SharedUIState.UIScalePercent) or 100, 75, 125)
        local requestedScale = scalePercent / 100
        local landscape = viewport.X > viewport.Y

        local baseWidth = self.BaseWidth
        local baseHeight = self.BaseHeight
        if phoneLayout then
            if landscape then
                baseWidth = math.min(560, math.max(420, math.floor((viewport.X - 18) / math.max(requestedScale, 0.75))))
                baseHeight = math.min(370, math.max(300, math.floor((viewport.Y - 18) / math.max(requestedScale, 0.75))))
            else
                baseWidth = math.min(380, math.max(320, math.floor((viewport.X - 18) / math.max(requestedScale, 0.75))))
                baseHeight = math.min(620, math.max(430, math.floor((viewport.Y - 18) / math.max(requestedScale, 0.75))))
            end
        end

        local fitScale = math.min(
            (viewport.X - 12) / math.max(baseWidth, 1),
            (viewport.Y - 12) / math.max(baseHeight, 1)
        )
        local effectiveScale = math.max(0.60, math.min(requestedScale, fitScale))

        self.LayoutMode = requestedMode
        self.ResolvedLayout = resolved
        self.UIScalePercent = scalePercent
        self.FullSize = UDim2.fromOffset(baseWidth, baseHeight)
        self.MainScale.Scale = effectiveScale
        self.ShadowScale.Scale = effectiveScale

        local headerHeight = phoneLayout and 31 or 24
        local tabHeight = phoneLayout and 29 or 22
        local tabY = phoneLayout and 35 or 27
        local contentY = phoneLayout and 70 or 57
        local bottomPad = phoneLayout and 79 or 65

        titleBar.Size = UDim2.new(1, -4, 0, headerHeight)
        close.Size = UDim2.fromOffset(phoneLayout and 27 or 18, phoneLayout and 27 or 19)
        minimize.Position = UDim2.new(1, phoneLayout and -30 or -20, 0, 2)
        minimize.Size = UDim2.fromOffset(phoneLayout and 27 or 18, phoneLayout and 27 or 18)
        dragHandle.Size = UDim2.new(1, phoneLayout and -62 or -42, 1, 0)
        accentTop.Position = UDim2.fromOffset(2, phoneLayout and 33 or 26)
        tabBar.Position = UDim2.fromOffset(2, tabY)
        tabBar.Size = UDim2.new(1, -4, 0, tabHeight)

        -- The tab separators must follow the responsive tab bar. Leaving these
        -- at the desktop Y coordinate makes the dark line cut through Phone tabs.
        local separatorY = tabY + tabHeight
        tabSeparatorDark.Position = UDim2.fromOffset(2, separatorY)
        tabSeparator.Position = UDim2.fromOffset(2, separatorY + 1)

        columnsHost.Position = UDim2.fromOffset(phoneLayout and 5 or 8, contentY)
        columnsHost.Size = UDim2.new(1, phoneLayout and -10 or -16, 1, -bottomPad)

        for _, tab in ipairs(self.Tabs or {}) do
            if tab.Button then
                local baseTabWidth = tab.Button:GetAttribute("PuckBaseTabWidth") or tab.Button.Size.X.Offset
                tab.Button.Size = UDim2.fromOffset(baseTabWidth + (phoneLayout and 10 or 0), tabHeight)
            end
            if tab._ReflowSections then
                tab:_ReflowSections()
            end
        end

        updateResponsiveRows(phoneLayout)
        updateResponsiveTextSizes(phoneLayout)

        if self.Minimized then
            main.Size = UDim2.fromOffset(baseWidth, phoneLayout and 34 or 27)
            shadow.Size = main.Size
            -- A shadow offset looks like a black bar underneath the collapsed
            -- title bar. Hide it completely while minimized.
            shadow.Visible = false
        else
            main.Size = self.FullSize
            shadow.Size = self.FullSize
            shadow.Visible = self.Visible ~= false
        end

        notificationHolder.Size = UDim2.fromOffset(
            math.min(phoneLayout and 340 or 290, math.max(220, viewport.X - 18)),
            math.max(220, viewport.Y - 20)
        )

        if self.DeviceStatusLabel and self.DeviceStatusLabel.Set then
            local inputName = UserInputService.TouchEnabled and "Touch" or "Keyboard/Mouse"
            self.DeviceStatusLabel:Set(string.format(
                "%s • %s • %dx%d • %d%%",
                inputName,
                resolved,
                math.floor(viewport.X),
                math.floor(viewport.Y),
                scalePercent
            ))
        end

        -- Responsive reflow may resize the contents, but it never moves a window
        -- the user has dragged. Only untouched windows are re-centered.
        if not self.UserPositioned then
            self:Center()
        end
    end

    function window:SetLayoutMode(mode)
        SharedUIState.LayoutMode = normalizeLayoutMode(mode)
        for otherWindow in pairs(SharedUIState.Windows) do
            if otherWindow and otherWindow.ApplyResponsiveLayout then
                otherWindow:ApplyResponsiveLayout()
            end
        end
        saveSharedUIPreferences()
        return SharedUIState.LayoutMode
    end

    function window:SetUIScalePercent(value)
        SharedUIState.UIScalePercent = math.clamp(tonumber(value) or 100, 75, 125)
        for otherWindow in pairs(SharedUIState.Windows) do
            if otherWindow and otherWindow.ApplyResponsiveLayout then
                otherWindow:ApplyResponsiveLayout()
            end
        end
        saveSharedUIPreferences()
        return SharedUIState.UIScalePercent
    end

    ------------------------------------------------------------------------
    -- Shared persistent configuration
    ------------------------------------------------------------------------
    local configSettings = type(settings.Configs) == "table" and settings.Configs or {}
    local configId = sanitizeFileComponent(
        settings.ConfigId or settings.GuiName or settings.Name or settings.Title,
        "PuckAFK"
    )

    local config = {
        Enabled = settings.DisableConfigs ~= true,
        Available = false,
        Persistent = false,
        KnownProfiles = {},
        Root = tostring(configSettings.Root or SharedConfigState.Root),
        Id = configId,
        Folder = "",
        MetaPath = "",
        Selected = ConfigRecovery.name(configSettings.DefaultProfile or "default", "default"),
        AutoSave = SharedConfigState.AutoSaveDefault == true,
        AutoLoad = SharedConfigState.AutoLoadDefault == true,
        Controls = {},
        LoadedValues = {},
        ControlDefs={}, ControlDefaults={}, ControlOrder={}, PendingRestores=0,
        LastRegisteredAt=os.clock(), ApplyEpoch=0, ApplyErrors=0, Closing=false,
        Revision=0, MetaRevision=0, AutoSaveBlocked=false, ExplicitFinalize=configSettings.ExplicitFinalize==true, Finalized=false,
        Applying = false,
        Ready = false,
        LastFingerprint = nil,
        StatusLabel = nil,
        ProfilesDropdown = nil,
        ProfileInput = nil,
    }

    config.Folder = config.Root .. "/" .. config.Id
    config.MetaPath = config.Folder .. "/_meta.json"
    config.Persistent = config.Enabled
        and FileAPI.Write ~= nil and FileAPI.Read ~= nil
    config.Available = config.Persistent
    config.CanRead = config.Enabled and rawRead ~= nil
    local bucketKey = config.Root .. "/" .. config.Id
    MemoryConfigStore[bucketKey] = MemoryConfigStore[bucketKey]
        or {Profiles = {}, Meta = nil}
    local memory = MemoryConfigStore[bucketKey]
    config.MemoryProfiles = memory.Profiles
    config.Highlighted=config.Selected

    if configSettings.AutoSave ~= nil then
        config.AutoSave = configSettings.AutoSave == true
    end
    if configSettings.AutoLoad ~= nil then
        config.AutoLoad = configSettings.AutoLoad == true
    end

    window.Config = config

    local function configFilePath(profile)
        return config.Folder
            .. "/"
            .. ConfigRecovery.name(profile, "default")
            .. ".json"
    end

    local function setConfigStatus(text)
        local value = tostring(text or "")
        if config.StatusLabel and config.StatusLabel.Set then
            config.StatusLabel:Set(value)
        end
    end

    local function primaryPaths(path)
        local candidates={path,flatConfigPath(path)}
        -- AFS previously used slash-to-underscore flat files.
        if configSettings.LegacySlashFlat==true then
            local oldFlat=tostring(path):gsub("\\","/"):gsub("/","_")
            if oldFlat~=path and oldFlat~=candidates[2] then table.insert(candidates,oldFlat) end
        end
        return candidates
    end
    local function paths(path)
        local candidates=primaryPaths(path)
        local count=#candidates
        for k=1,count do table.insert(candidates,candidates[k]..".bak") end
        return candidates
    end
    local function validateProfile(data)
        return ConfigRecovery.profile(data,config.Id,configSettings.LegacyConfigIds)
    end
    local function readDisk(path,validator)
        if config.CanRead then return ConfigRecovery.read(rawRead,jsonDecode,paths(path),validator) end
    end
    local function writeDisk(path,encoded,validator)
        ensureFolderPath(config.Folder)
        local reason
        for _,target in ipairs(primaryPaths(path)) do
            local ok,why=ConfigRecovery.write(rawRead,rawWrite,target,encoded,jsonDecode,validator,rawIsFile,true)
            if ok then return true end
            reason=why
        end
        return false,reason
    end
    local function anyCopy(path)
        if not config.CanRead then return false end
        for _,target in ipairs(paths(path)) do
            local ok,body=pcall(rawRead,target)
            if ok and type(body)=="string" then return true end
            if rawIsFile then local checked,present=pcall(rawIsFile,target);if checked and present then return true end end
        end
        return false
    end
    local function readProfile(name)
        local disk,source=readDisk(configFilePath(name),validateProfile)
        local cached=validateProfile(config.MemoryProfiles[name])
        if cached and (not disk or cached.Revision>disk.Revision) then return cached,"session" end
        return disk,source and (source:sub(-4)==".bak" and "backup" or "disk")
    end
    local function cleanName(name)
        if type(name)~="string" then return nil end
        local clean=ConfigRecovery.name(name,"")
        return clean~="" and clean or nil
    end
    function window:_SaveConfigMeta()
        if not config.Enabled then return false end
        local profiles={}
        for name,present in pairs(config.KnownProfiles) do if present then table.insert(profiles,name) end end
        table.sort(profiles)
        local old=readDisk(config.MetaPath,ConfigRecovery.meta)
        local cached=ConfigRecovery.meta(memory.Meta)
        config.MetaRevision=math.max(config.MetaRevision,old and old.Revision or 0,cached and cached.Revision or 0)+1
        local data={Version=2,Selected=config.Selected,AutoSave=config.AutoSave,AutoLoad=config.AutoLoad,Profiles=profiles,Revision=config.MetaRevision}
        memory.Meta=data
        if not config.Persistent then return true end
        local encoded=jsonEncode(data)
        if not encoded then return false end
        return writeDisk(config.MetaPath,encoded,ConfigRecovery.meta)
    end
    local function loadConfigMeta()
        local data=readDisk(config.MetaPath,ConfigRecovery.meta)
        local cached=ConfigRecovery.meta(memory.Meta)
        if cached and (not data or cached.Revision>data.Revision) then data=cached end
        if not data then return end
        config.MetaRevision=data.Revision
        if data.Selected then config.Selected=data.Selected end
        config.Highlighted=config.Selected
        if type(data.AutoSave)=="boolean" then config.AutoSave=data.AutoSave end
        if type(data.AutoLoad)=="boolean" then config.AutoLoad=data.AutoLoad end
        for _,name in ipairs(data.Profiles) do config.KnownProfiles[name]=true end
    end

    function window:_SnapshotConfigValues()
        local values = {}

        for key, control in pairs(config.Controls) do
            if control and control.Get then
                local ok, value = pcall(function()
                    return control:Get()
                end)

                if ok then
                    local valueType = typeof(value)
                    if valueType == "boolean"
                        or valueType == "number"
                        or valueType == "string" then
                        values[key] = value
                    end
                end
            end
        end

        return values
    end

    function window:_ConfigFingerprint()
        local snapshot=self:_SnapshotConfigValues()
        local keys={}
        for key in pairs(snapshot) do table.insert(keys,key) end
        table.sort(keys)
        local ordered={}
        for _,key in ipairs(keys) do table.insert(ordered,{key,snapshot[key]}) end
        return jsonEncode(ordered) or ""
    end
    function window:_WriteConfig(profile,showNotification,explicit)
        if not config.Enabled or config.Closing or not config.Ready or config.Applying or config.PendingRestores>0 then return false end
        explicit=explicit==true or showNotification==true
        if config.AutoSaveBlocked and not explicit then return false end
        local name=cleanName(profile or config.Selected)
        if not name then setConfigStatus("Invalid or reserved profile name");return false end
        local previous=readProfile(name)
        local old=previous and previous.Values or {}
        if name==config.Selected then old=ConfigRecovery.merge(old,config.LoadedValues) end
        if config.ImportValues then old=ConfigRecovery.merge(old,config.ImportValues) end
        local revision=math.max(config.Revision,previous and previous.Revision or 0)+1
        local payload={Version=2,PuckUIVersion=PuckUI.Version,ConfigId=config.Id,Profile=name,
            Revision=revision,Values=ConfigRecovery.merge(old,self:_SnapshotConfigValues())}
        local encoded=jsonEncode(payload)
        if not encoded then setConfigStatus("Save failed • invalid config data");return false end
        config.MemoryProfiles[name]=payload
        config.KnownProfiles[name]=true
        local diskSaved=false
        if config.Persistent then
            local ok,reason=writeDisk(configFilePath(name),encoded,validateProfile)
            diskSaved=ok
            config.LastWriteError=ok and nil or tostring(reason)
        end
        if diskSaved or not config.Persistent then
            config.Selected=name;config.Highlighted=name;config.Revision=revision
            config.LoadedValues=payload.Values
            config.AutoSaveBlocked=false
            config.LastFingerprint=self:_ConfigFingerprint()
            config.LastFailedSaveAt=nil
            self:_SaveConfigMeta()
        else config.LastFailedSaveAt=os.clock() end
        setConfigStatus((diskSaved and "Saved to disk" or "Session only").." • "..name)
        if showNotification then PuckUI:Notify({Title="Configs",Content=diskSaved and ("Saved permanently: "..name) or ("Saved for this session only: "..name),Duration=3}) end
        return diskSaved or not config.Persistent
    end
    local function restoreControl(key,value)
        local control=config.Controls[key]
        if not control or not control.Set then return true end
        local default=config.ControlDefaults[key]
        local valid,normalized=pcall(ConfigRecovery.validate,value,default,config.ControlDefs[key])
        if not valid then normalized=default end
        if normalized==nil then return true end
        local before=default
        if control.Get then local ok,v=pcall(control.Get,control);if ok then before=v end end
        local setter=control._SetConfig or control.Set
        local ok,err=pcall(setter,control,normalized)
        if not ok then
            config.ApplyErrors+=1;config.LastApplyError=tostring(err);config.AutoSaveBlocked=true
            if before~=nil then pcall(setter,control,before) end
        end
        return ok
    end
    local function resolveValue(key)
        local value=config.LoadedValues[key]
        if value~=nil then return value end
        local def=config.ControlDefs[key] or {}
        if type(def.ConfigAliases)=="table" then
            local matched,count=nil,0
            for _,alias in ipairs(def.ConfigAliases) do
                if config.LoadedValues[alias]~=nil then matched=config.LoadedValues[alias];count+=1 end
            end
            if count==1 then return matched end
        end
    end
    function window:_ApplyConfigValues(values)
        if type(values)~="table" or config.Closing or config.PendingRestores>0 then return false end
        config.ApplyEpoch+=1;config.Applying=true;config.ApplyErrors=0
        config.LoadedValues=ConfigRecovery.copy(values)
        for _,key in ipairs(config.ControlOrder) do
            if config.Closing then break end
            restoreControl(key,resolveValue(key))
        end
        config.Applying=false
        config.LastFingerprint=self:_ConfigFingerprint()
        return config.ApplyErrors==0 and not config.Closing
    end
    function window:_ReadConfig(profile,showNotification)
        if not config.Enabled or config.Closing or config.Applying or config.PendingRestores>0 then return false end
        local name=cleanName(profile or config.Selected)
        if not name then setConfigStatus("Invalid or reserved profile name");return false end
        local data,source=readProfile(name)
        if not data then setConfigStatus("Not found or unreadable • "..name);return false end
        config.AutoSaveBlocked=false
        if not self:_ApplyConfigValues(data.Values) then
            config.AutoSaveBlocked=true
            setConfigStatus("Profile partially applied • automatic saving paused")
            return false
        end
        config.Selected=name;config.Highlighted=name;config.Revision=data.Revision
        self:_SaveConfigMeta()
        setConfigStatus("Loaded ("..tostring(source)..") • "..name)
        if showNotification then PuckUI:Notify({Title="Configs",Content="Loaded "..name.." ("..tostring(source)..")",Duration=3}) end
        return true
    end

    function window:_DeleteConfig(profile)
        local name=cleanName(profile or config.Selected)
        if not name then return false end
        local path=configFilePath(name)
        if not config.MemoryProfiles[name] and not anyCopy(path) then setConfigStatus("Not found • "..name);return false end
        if config.CanRead and anyCopy(path) and not config.Persistent then
            setConfigStatus("Delete unavailable • read-only storage");return false
        end
        if config.Persistent then
            local candidates=paths(path)
            for k=#candidates,1,-1 do
                local target=candidates[k]
                local ok,raw=pcall(rawRead,target)
                local exists=ok and type(raw)=="string"
                if rawIsFile then local check,present=pcall(rawIsFile,target);exists=exists or (check and present==true) end
                if exists then
                    if not rawDelete then setConfigStatus("Delete unavailable");return false end
                    local deleted,result=pcall(rawDelete,target)
                    if not deleted or result==false then setConfigStatus("Delete incomplete • "..name);return false end
                end
            end
            if anyCopy(path) then setConfigStatus("Delete incomplete • "..name);return false end
        end
        config.MemoryProfiles[name]=nil;config.KnownProfiles[name]=nil
        if config.Selected==name then
            config.Selected="default";config.LoadedValues={};config.AutoSaveBlocked=true
            config.LastFingerprint=self:_ConfigFingerprint()
        end
        config.Highlighted=config.Selected
        self:_SaveConfigMeta();setConfigStatus("Deleted • "..name)
        return true
    end

    function window:_ListConfigProfiles()
        local found = {}
        local seen = {}

        local function add(name)
            local clean = cleanName(name)
            if clean and not seen[clean] then
                seen[clean] = true
                table.insert(found, clean)
            end
        end

        add(config.Selected)
        add("default")
        for name in pairs(config.KnownProfiles) do add(name) end
        for name in pairs(config.MemoryProfiles) do add(name) end

        if config.Available and FileAPI.ListFiles then
            local ok, files = pcall(FileAPI.ListFiles, config.Folder)
            if ok and type(files) == "table" then
                for _, path in ipairs(files) do
                    local normalized = tostring(path):gsub("\\", "/")
                    local name = normalized:match("([^/]+)%.json$")
                    if name and name ~= "_meta" then
                        add(name)
                    end
                end
            end
        end

        table.sort(found)
        return found
    end

    function window:_RegisterConfigControl(tab,data,control)
        if not config.Enabled or config.Closing or not control or type(data)~="table" or data.NoConfig==true then return end
        local base=data.ConfigKey or data.Flag or data.Name or data.Text
        if base==nil then return end
        local key=tostring(tab.Name).."."..tostring(base)
        if config.Controls[key] and config.Controls[key]~=control then
            local suffix,original=2,key
            while config.Controls[key] do key=original.."#"..tostring(suffix);suffix+=1 end
        end
        if not config.Controls[key] then table.insert(config.ControlOrder,key) end
        config.Controls[key]=control;config.ControlDefs[key]=data
        if control.Get then local ok,v=pcall(control.Get,control);if ok then config.ControlDefaults[key]=v end end
        config.LastRegisteredAt=os.clock();config.Ready=false
        local loaded=resolveValue(key)
        if loaded~=nil and control.Set then
            local epoch=config.ApplyEpoch
            config.PendingRestores+=1
            config.Applying=true
            task.defer(function()
                if not config.Closing and epoch==config.ApplyEpoch then
                    local ok,err=pcall(restoreControl,key,loaded)
                    if not ok then config.ApplyErrors+=1;config.LastApplyError=tostring(err);config.AutoSaveBlocked=true end
                end
                config.PendingRestores=math.max(0,config.PendingRestores-1)
                if config.PendingRestores==0 then config.Applying=false end
            end)
        end
    end
    if config.Enabled then
        if config.Persistent then ensureFolderPath(config.Folder) end
        loadConfigMeta()
        local loaded,source=readProfile(config.Selected)
        config.ProfileExisted=loaded~=nil or anyCopy(configFilePath(config.Selected))
        if config.AutoLoad and loaded then
            config.LoadedValues=loaded.Values;config.Revision=loaded.Revision;config.LoadSource=source
        elseif config.ProfileExisted then
            config.AutoSaveBlocked=true
        end
    end

    self.Window = window
    SharedUIState.Windows[window] = true

    -- Roblox desktop window resizing can report several intermediate viewport
    -- sizes. A one-shot deferred clamp may therefore use stale dimensions. Each
    -- resize starts a short settle sequence; newer resize events cancel older
    -- sequences. The working drag system is not touched by this path.
    local viewportSettleGeneration = 0

    local function settleViewportResize()
        viewportSettleGeneration += 1
        local generation = viewportSettleGeneration

        task.spawn(function()
            if not (window.ScreenGui and window.ScreenGui.Parent) then
                return
            end

            -- Apply immediately so the responsive mode/fit scale starts moving
            -- toward the new desktop-window dimensions.
            window:ApplyResponsiveLayout()

            -- Re-check for several rendered frames. This covers the camera
            -- viewport update, UIScale update and AbsoluteSize propagation.
            for pass = 1, 6 do
                RunService.RenderStepped:Wait()
                if generation ~= viewportSettleGeneration then
                    return
                end
                if not (window.ScreenGui and window.ScreenGui.Parent) then
                    return
                end

                -- Re-run layout once more after Roblox has published the new
                -- viewport, then clamp against the real rendered Main rectangle.
                if pass == 2 or pass == 4 then
                    window:ApplyResponsiveLayout()
                end

                local margin = window.Minimized and 6
                    or (window.ResolvedLayout == "Phone" and 6 or 8)
                window:ClampRenderedToViewport(margin)
            end
        end)
    end

    local function connectViewportCamera(camera)
        if not camera then
            return
        end
        table.insert(window.ResponsiveConnections, camera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
            settleViewportResize()
        end))
    end

    connectViewportCamera(workspace.CurrentCamera)
    table.insert(window.ResponsiveConnections, workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
        connectViewportCamera(workspace.CurrentCamera)
        settleViewportResize()
    end))

    ------------------------------------------------------------------------
    -- WindowMover dragging
    --
    -- This intentionally mirrors the simple, proven dragStart/startPos/delta
    -- pattern used by established Roblox UI libraries, but applies it to an
    -- unscaled outer mover instead of the visible/scaled Main frame.
    ------------------------------------------------------------------------
    local dragging = false
    local dragInput = nil
    local dragStart = nil
    local startPosition = nil
    local activeTouch = nil
    local closeOpenPopup = function() end

    local function mousePosition(input)
        if input and input.UserInputType == Enum.UserInputType.Touch then
            return Vector2.new(input.Position.X, input.Position.Y)
        end
        local p = UserInputService:GetMouseLocation()
        return Vector2.new(p.X, p.Y)
    end

    local DRAG_EDGE_MARGIN = 6

    local function updateDrag(input)
        if not dragging or not dragStart or not startPosition then
            return
        end

        local current = mousePosition(input)
        local delta = current - dragStart

        -- Raw target position, before clamping.
        local targetX = startPosition.X.Offset + delta.X
        local targetY = startPosition.Y.Offset + delta.Y

        -- Clamp live, using whatever size the window is currently rendered at
        -- (minimized title bar vs full expanded window), so it can never be
        -- dragged even partially off any edge of the viewport.
        local viewport = getViewportSize()
        local size = window:_RenderedWindowSize(window.Minimized and "Current" or "Expanded")
        local margin = DRAG_EDGE_MARGIN
        local maxX = math.max(margin, viewport.X - size.X - margin)
        local maxY = math.max(margin, viewport.Y - size.Y - margin)
        local clampedX = math.clamp(targetX, margin, maxX)
        local clampedY = math.clamp(targetY, margin, maxY)

        mover.Position = UDim2.new(
            startPosition.X.Scale,
            clampedX,
            startPosition.Y.Scale,
            clampedY
        )
    end

    dragHandle.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then

            closeOpenPopup()
            dragging = true
            window.UserPositioned = true
            dragStart = mousePosition(input)
            startPosition = mover.Position
            activeTouch = input.UserInputType == Enum.UserInputType.Touch and input or nil

            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                    dragInput = nil
                    dragStart = nil
                    startPosition = nil
                    activeTouch = nil
                end
            end)
        end
    end)

    dragHandle.InputChanged:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseMovement
            or input.UserInputType == Enum.UserInputType.Touch then
            dragInput = input
        end
    end)

    UserInputService.InputChanged:Connect(function(input)
        if not dragging then return end

        if activeTouch then
            if input == activeTouch then
                updateDrag(input)
            end
        elseif input.UserInputType == Enum.UserInputType.MouseMovement then
            -- Use the global mouse location so dragging remains smooth even when
            -- the cursor leaves the narrow title-bar hitbox.
            updateDrag(input)
        end
    end)

    UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or (activeTouch ~= nil and input == activeTouch) then
            dragging = false
            dragInput = nil
            dragStart = nil
            startPosition = nil
            activeTouch = nil
            -- Deliberately no clamp, re-center, tween, anchor change or Position
            -- write here. Drop means exactly drop.
        end
    end)

    ------------------------------------------------------------------------
    -- Popup management
    ------------------------------------------------------------------------
    function window:ClosePopup()
        local popup = self.OpenPopup
        self.OpenPopup = nil
        if popup and popup.Close then
            popup:Close()
        end
    end

    closeOpenPopup = function()
        window:ClosePopup()
    end

    function window:SetCloseCallback(callback)
        self.CloseCallback = callback
    end

    function window:SetTitle(text)
        self.TitleLabel.Text = tostring(text or "")
    end

    function window:SetVisible(state)
        local visible = state == true
        if self.Visible == visible and self.Main and self.Main.Visible == visible then
            return
        end

        self.VisibilityAnimationGeneration += 1
        local generation = self.VisibilityAnimationGeneration
        self.Visible = visible

        if visible then
            safeSet(self.Main, "Visible", true)
            safeSet(self.Main, "GroupTransparency", 1)

            if shadow and not self.Minimized then
                safeSet(shadow, "Visible", true)
                safeSet(shadow, "BackgroundTransparency", 1)
                motionTween(
                    shadow,
                    Motion.Visibility,
                    Enum.EasingStyle.Quad,
                    Enum.EasingDirection.Out,
                    {BackgroundTransparency = 0.5}
                )
            end

            motionTween(
                self.Main,
                Motion.Visibility,
                Enum.EasingStyle.Quad,
                Enum.EasingDirection.Out,
                {GroupTransparency = 0}
            )
        else
            self:ClosePopup()

            motionTween(
                self.Main,
                Motion.Visibility,
                Enum.EasingStyle.Quad,
                Enum.EasingDirection.In,
                {GroupTransparency = 1}
            )

            if shadow and shadow.Visible then
                motionTween(
                    shadow,
                    Motion.Visibility,
                    Enum.EasingStyle.Quad,
                    Enum.EasingDirection.In,
                    {BackgroundTransparency = 1}
                )
            end

            task.delay(Motion.Visibility + 0.02, function()
                if generation ~= self.VisibilityAnimationGeneration or self.Visible then
                    return
                end
                safeSet(self.Main, "Visible", false)
                if shadow then
                    safeSet(shadow, "Visible", false)
                end
            end)
        end
    end

    function window:Toggle()
        self:SetVisible(not self.Visible)
    end

    function window:_ApplyToggleKey(key)
        local keyCode

        if typeof(key) == "EnumItem" and key.EnumType == Enum.KeyCode then
            keyCode = key
        else
            keyCode = Enum.KeyCode[tostring(key or "")]
        end

        if not keyCode or keyCode == Enum.KeyCode.Unknown then
            return false
        end

        self.ToggleKeyCode = keyCode
        self.ToggleKeyName = keyCode.Name

        for _, control in ipairs(self.KeybindDisplays or {}) do
            if control and control._SetKeyName then
                control:_SetKeyName(self.ToggleKeyName)
            end
        end

        return true
    end

    function window:SetToggleKey(key)
        local keyCode

        if typeof(key) == "EnumItem" and key.EnumType == Enum.KeyCode then
            keyCode = key
        else
            keyCode = Enum.KeyCode[tostring(key or "")]
        end

        if not keyCode or keyCode == Enum.KeyCode.Unknown then
            return false
        end

        SharedUIState.ToggleKeyName = keyCode.Name

        -- Broadcast the new key to every PuckAFK window currently loaded.
        for otherWindow in pairs(SharedUIState.Windows) do
            if otherWindow and otherWindow._ApplyToggleKey then
                otherWindow:_ApplyToggleKey(keyCode)
            end
        end

        return true
    end

    function window:GetToggleKey()
        return self.ToggleKeyName
    end

    function window:Destroy()
        -- Avoid dropping changes when unloading between two auto-save checks.
        if config.Closing then return end
        if config.Enabled and config.AutoSave and config.Ready and not config.AutoSaveBlocked
            and not config.Applying and config.PendingRestores==0
            and self:_ConfigFingerprint()~=config.LastFingerprint then
            pcall(function() self:_WriteConfig(config.Selected,false) end)
        end
        config.Closing=true;config.ApplyEpoch+=1
        self:ClosePopup()
        SharedUIState.Windows[self] = nil

        for _, connection in ipairs(self.ResponsiveConnections or {}) do
            pcall(function() connection:Disconnect() end)
        end
        self.ResponsiveConnections = {}

        if SharedUIState.CapturingWindow == self then
            SharedUIState.CapturingWindow = nil
            SharedUIState.CapturingControl = nil
        end

        if self.ScreenGui then
            self.ScreenGui:Destroy()
        end
    end

    function window:SelectTab(tab)
        if not tab or self.CurrentTab == tab then
            return
        end

        self:ClosePopup()
        self.TabAnimationGeneration += 1
        local generation = self.TabAnimationGeneration
        local previous = self.CurrentTab
        local previousIndex = previous and tonumber(previous.Index) or tonumber(tab.Index) or 1
        local nextIndex = tonumber(tab.Index) or previousIndex
        local direction = nextIndex >= previousIndex and 1 or -1
        local travel = window.ResolvedLayout == "Phone" and 10 or 14

        -- Clean up any stale outgoing tab from a very rapid sequence of clicks.
        -- Only the immediately previous and incoming tabs participate in the
        -- transition; everything else must be non-interactive and hidden.
        for _, otherTab in ipairs(self.Tabs or {}) do
            if otherTab ~= previous and otherTab ~= tab and otherTab.Container then
                otherTab.Container.Visible = false
                otherTab.Container.GroupTransparency = 0
                otherTab.Container.Position = UDim2.fromOffset(0, 0)
                if otherTab.Highlight then
                    otherTab.Highlight.Visible = false
                    otherTab.Highlight.BackgroundTransparency = 0
                    otherTab.Highlight.Size = UDim2.new(1, 0, 0, 1)
                end
            end
        end

        self.CurrentTab = tab

        if previous then
            motionTween(
                previous.Button,
                Motion.Tab,
                Enum.EasingStyle.Quad,
                Enum.EasingDirection.Out,
                {TextColor3 = Theme.Text}
            )
            motionTween(
                previous.Highlight,
                Motion.Tab * 0.75,
                Enum.EasingStyle.Quad,
                Enum.EasingDirection.In,
                {
                    BackgroundTransparency = 1,
                    Size = UDim2.new(0.18, 0, 0, 1),
                }
            )
            motionTween(
                previous.Container,
                Motion.Tab,
                Enum.EasingStyle.Quart,
                Enum.EasingDirection.Out,
                {
                    GroupTransparency = 1,
                    Position = UDim2.fromOffset(-direction * travel, 0),
                }
            )
        end

        tab.Container.Visible = true
        tab.Container.GroupTransparency = 1
        tab.Container.Position = UDim2.fromOffset(direction * travel, 0)
        tab.Highlight.BackgroundColor3 = Theme.Accent
        tab.Highlight.BackgroundTransparency = 1
        tab.Highlight.Size = UDim2.new(0.18, 0, 0, 1)
        tab.Highlight.Visible = true

        motionTween(
            tab.Button,
            Motion.Tab,
            Enum.EasingStyle.Quad,
            Enum.EasingDirection.Out,
            {TextColor3 = Theme.Accent}
        )
        motionTween(
            tab.Highlight,
            Motion.Tab,
            Enum.EasingStyle.Quart,
            Enum.EasingDirection.Out,
            {
                BackgroundTransparency = 0,
                Size = UDim2.new(1, 0, 0, 1),
            }
        )
        motionTween(
            tab.Container,
            Motion.Tab,
            Enum.EasingStyle.Quart,
            Enum.EasingDirection.Out,
            {
                GroupTransparency = 0,
                Position = UDim2.fromOffset(0, 0),
            }
        )

        if previous then
            task.delay(Motion.Tab + 0.025, function()
                if previous ~= self.CurrentTab and previous.Container and previous.Container.Parent then
                    previous.Container.Visible = false
                    previous.Container.GroupTransparency = 0
                    previous.Container.Position = UDim2.fromOffset(0, 0)
                    previous.Highlight.Visible = false
                    previous.Highlight.BackgroundTransparency = 0
                    previous.Highlight.Size = UDim2.new(1, 0, 0, 1)
                end
            end)
        end

        task.defer(function()
            if not tab.Button.Parent then return end
            local buttonLeft = tab.Button.AbsolutePosition.X - tabBar.AbsolutePosition.X + tabBar.CanvasPosition.X
            local buttonRight = buttonLeft + tab.Button.AbsoluteSize.X
            local visibleLeft = tabBar.CanvasPosition.X
            local visibleRight = visibleLeft + tabBar.AbsoluteSize.X
            local targetX = nil

            if buttonLeft < visibleLeft then
                targetX = math.max(0, buttonLeft - 4)
            elseif buttonRight > visibleRight then
                targetX = math.max(0, buttonRight - tabBar.AbsoluteSize.X + 4)
            end

            if targetX then
                -- CanvasPosition is not tweenable reliably in every executor, so
                -- step it over a few rendered frames instead of snapping.
                local startX = tabBar.CanvasPosition.X
                local started = os.clock()
                local duration = Motion.Tab
                while tabBar.Parent and os.clock() - started < duration do
                    local alpha = math.clamp((os.clock() - started) / duration, 0, 1)
                    local eased = 1 - ((1 - alpha) ^ 3)
                    tabBar.CanvasPosition = Vector2.new(startX + (targetX - startX) * eased, 0)
                    RunService.RenderStepped:Wait()
                end
                if tabBar.Parent then
                    tabBar.CanvasPosition = Vector2.new(targetX, 0)
                end
            end
        end)
    end

    -- Resolve this window to the current shared UI key.
    if not window:_ApplyToggleKey(SharedUIState.ToggleKeyName) then
        window:_ApplyToggleKey("K")
    end

    ------------------------------------------------------------------------
    -- Tabs and controls
    ------------------------------------------------------------------------
    function window:CreateTab(tabName, _icon)
        local tab = {
            Name = tostring(tabName),
            Window = self,
            Sections = {},
            _nextColumn = 1,
            _currentSection = nil,
            Index = #self.Tabs + 1,
        }

        local textSize = TextService:GetTextSize(tab.Name, 13, Enum.Font.Code, Vector2.new(1000, 18))
        local buttonWidth = math.max(38, textSize.X + 10)

        -- New tabs always begin from the left edge. This also clears stale
        -- CanvasPosition values left over by some executor/Studio UI states.
        if #self.Tabs == 0 then
            tabBar.CanvasPosition = Vector2.new(0, 0)
        end

        local button = create("TextButton", {
            Name = "Tab_" .. tab.Name,
            LayoutOrder = #self.Tabs + 1,
            Size = UDim2.fromOffset(buttonWidth, 22),
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            AutoButtonColor = false,
            Font = Enum.Font.Code,
            Text = tab.Name,
            TextSize = 13,
            TextColor3 = Theme.Text,
            ZIndex = 10,
            Parent = tabBar,
        })
        button:SetAttribute("PuckBaseTabWidth", buttonWidth)

        -- Aztup top/bottom highlight for active tab
        local highlight = create("Frame", {
            AnchorPoint = Vector2.new(0.5, 0),
            Position = UDim2.new(0.5, 0, 1, -1),
            Size = UDim2.new(1, 0, 0, 1),
            BackgroundColor3 = Theme.Accent,
            BorderSizePixel = 0,
            Visible = false,
            ZIndex = 11,
            Parent = button,
        })
        table.insert(window.AccentObjects, highlight)

        local container = create("CanvasGroup", {
            Name = "Content_" .. tab.Name,
            Size = UDim2.fromScale(1, 1),
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            ClipsDescendants = false,
            GroupTransparency = 0,
            Visible = false,
            ZIndex = 4,
            Parent = columnsHost,
        })

        local columns = {}
        local columnLayouts = {}

        local function updateColumnCanvas(index)
            local scroll = columns[index]
            local layout = columnLayouts[index]
            if not scroll or not layout then
                return
            end

            -- Manual CanvasSize is more reliable than nested AutomaticCanvasSize
            -- when this library is used through Studio/executor environments.
            local contentHeight = math.max(0, layout.AbsoluteContentSize.Y + 14)
            scroll.CanvasSize = UDim2.fromOffset(0, contentHeight)
        end

        for index = 1, 2 do
            local leftSide = index == 1
            local scroll = create("ScrollingFrame", {
                Name = "Column" .. tostring(index),
                Position = UDim2.new(leftSide and 0 or 0.5, leftSide and 0 or 4, 0, 0),
                Size = UDim2.new(0.5, -4, 1, 0),
                BackgroundTransparency = 1,
                BorderSizePixel = 0,
                CanvasSize = UDim2.new(),
                AutomaticCanvasSize = Enum.AutomaticSize.None,
                ScrollBarThickness = 2,
                ScrollBarImageColor3 = Color3.fromRGB(60, 60, 60),
                ScrollingDirection = Enum.ScrollingDirection.Y,
                ElasticBehavior = Enum.ElasticBehavior.Never,
                ClipsDescendants = true,
                ZIndex = 4,
                Parent = container,
            })

            local layout = create("UIListLayout", {
                SortOrder = Enum.SortOrder.LayoutOrder,
                Padding = UDim.new(0, 8),
                Parent = scroll,
            })

            create("UIPadding", {
                PaddingTop = UDim.new(0, 8),
                PaddingRight = UDim.new(0, leftSide and 3 or 0),
                PaddingBottom = UDim.new(0, 6),
                Parent = scroll,
            })

            layout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
                updateColumnCanvas(index)
            end)

            scroll:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
                if window.OpenPopup then
                    window:ClosePopup()
                end
            end)

            columns[index] = scroll
            columnLayouts[index] = layout
        end

        tab.Button = button
        tab.Highlight = highlight
        tab.Container = container
        tab.Columns = columns

        -- Reflow rules:
        --   1 section  -> one full-width column (fixes the giant empty right side)
        --   2+ sections -> stable two-column alternating layout
        -- We do not use AbsoluteContentSize to choose a column at creation time,
        -- because Roblox may not update it until a later render step.
        local function reflowSections()
            local count = #tab.Sections
            local phoneLayout = window.ResolvedLayout == "Phone"

            if phoneLayout or count <= 1 then
                columns[1].Visible = true
                columns[1].Position = UDim2.new(0, 0, 0, 0)
                columns[1].Size = UDim2.new(1, 0, 1, 0)
                columns[2].Visible = false
                columns[2].CanvasPosition = Vector2.new(0, 0)

                for _, existingSection in ipairs(tab.Sections) do
                    if existingSection.Frame.Parent ~= columns[1] then
                        existingSection.Frame.Parent = columns[1]
                    end
                end
            else
                columns[1].Visible = true
                columns[2].Visible = true
                columns[1].Position = UDim2.new(0, 0, 0, 0)
                columns[1].Size = UDim2.new(0.5, -4, 1, 0)
                columns[2].Position = UDim2.new(0.5, 4, 0, 0)
                columns[2].Size = UDim2.new(0.5, -4, 1, 0)

                for sectionIndex, existingSection in ipairs(tab.Sections) do
                    local targetColumn = ((sectionIndex - 1) % 2) + 1
                    if existingSection.Frame.Parent ~= columns[targetColumn] then
                        existingSection.Frame.Parent = columns[targetColumn]
                    end
                end
            end

            task.defer(function()
                updateColumnCanvas(1)
                updateColumnCanvas(2)
            end)
        end

        tab._ReflowSections = reflowSections

        function tab:CreateSection(sectionName)
            local section = {
                Name = tostring(sectionName or "Section"),
                Tab = self,
            }

            local frame = create("Frame", {
                Name = "Section_" .. section.Name,
                Size = UDim2.new(1, -2, 0, 24),
                BackgroundColor3 = Theme.SectionInner,
                BackgroundTransparency = 0.5,
                BorderColor3 = Theme.BorderDark,
                BorderSizePixel = 1,
                ClipsDescendants = false,
                ZIndex = 5,
                Parent = columns[1],
            })

            create("UIStroke", {
                Color = Theme.Border,
                Thickness = 1,
                Parent = frame,
            })

            -- Section accent is a real top border. The title sits below it rather
            -- than being centred on the line, which avoids the line-through-text
            -- look at phone resolutions and non-100% UI scales.
            local topAccentLine = create("Frame", {
                Position = UDim2.fromOffset(0, 0),
                Size = UDim2.new(1, 0, 0, 1),
                BackgroundColor3 = Theme.Accent,
                BorderSizePixel = 0,
                ZIndex = 7,
                Parent = frame,
            })
            table.insert(window.AccentObjects, topAccentLine)

            local titleWidth = TextService:GetTextSize(section.Name, 12, Enum.Font.Code, Vector2.new(1000, 16)).X + 6

            local headerPatch = create("Frame", {
                Position = UDim2.fromOffset(8, 3),
                Size = UDim2.fromOffset(titleWidth, 16),
                BackgroundTransparency = 1,
                BorderSizePixel = 0,
                ZIndex = 7,
                Parent = frame,
            })

            local header = codeLabel(headerPatch, section.Name, 12, Theme.Text, 8)
            header.Position = UDim2.fromOffset(0, 0)
            header.Size = UDim2.new(1, 0, 1, 0)
            header.TextXAlignment = Enum.TextXAlignment.Left

            local body = create("Frame", {
                Name = "Body",
                Position = UDim2.fromOffset(8, 22),
                Size = UDim2.new(1, -16, 0, 0),
                BackgroundTransparency = 1,
                BorderSizePixel = 0,
                ClipsDescendants = false,
                ZIndex = 6,
                Parent = frame,
            })

            local bodyLayout = create("UIListLayout", {
                SortOrder = Enum.SortOrder.LayoutOrder,
                Padding = UDim.new(0, 4),
                Parent = body,
            })

            create("UIPadding", {
                PaddingBottom = UDim.new(0, 8),
                Parent = body,
            })

            local function updateSectionSize()
                local bodyHeight = math.max(0, bodyLayout.AbsoluteContentSize.Y + 8)
                body.Size = UDim2.new(1, -16, 0, bodyHeight)
                frame.Size = UDim2.new(1, -2, 0, math.max(36, 22 + bodyHeight))
            end

            bodyLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
                updateSectionSize()
                task.defer(function()
                    updateColumnCanvas(1)
                    updateColumnCanvas(2)
                end)
            end)

            section.Frame = frame
            section.Body = body

            function section:Set(newName)
                self.Name = tostring(newName or "")
                header.Text = self.Name
                local newWidth = TextService:GetTextSize(self.Name, 12, Enum.Font.Code, Vector2.new(1000, 16)).X + 6
                headerPatch.Size = UDim2.fromOffset(newWidth, 14)
            end

            table.insert(self.Sections, section)
            self._currentSection = section
            reflowSections()

            task.defer(updateSectionSize)
            return section
        end

        local function addControlFrame(height)
            local section = getCurrentSection(tab)
            local phoneFactor = window.ResolvedLayout == "Phone" and 1.10 or 1
            local row = create("Frame", {
                Size = UDim2.new(1, 0, 0, math.floor(height * phoneFactor + 0.5)),
                BackgroundTransparency = 1,
                BorderSizePixel = 0,
                ClipsDescendants = false,
                ZIndex = 6,
                Parent = section.Body,
            })
            row:SetAttribute("PuckControlBaseHeight", height)
            return row
        end

        function tab:CreateDivider()
            local row = addControlFrame(9)
            local divider = create("Frame", {
                Position = UDim2.fromOffset(0, 4),
                Size = UDim2.new(1, 0, 0, 1),
                BackgroundColor3 = Theme.Border,
                BorderSizePixel = 0,
                ZIndex = 7,
                Parent = row,
            })

            local object = {}
            function object:Set(visible)
                divider.Visible = visible ~= false
            end
            return object
        end

        function tab:CreateLabel(text, _icon, color)
            local row = addControlFrame(17)
            local label = codeLabel(row, text, 11, color or Theme.DimText, 7)
            label.Size = UDim2.fromScale(1, 1)
            label.TextTruncate = Enum.TextTruncate.AtEnd

            local object = {
                Label = label,
            }

            function object:Set(value, _newIcon, newColor)
                safeSet(label, "Text", tostring(value or ""))
                if typeof(newColor) == "Color3" then
                    safeSet(label, "TextColor3", newColor)
                end
            end

            return object
        end

        function tab:CreateParagraph(data)
            data = data or {}

            local contentText = tostring(data.Content or "")
            local rowHeight = tonumber(data.Height) or 50
            if #contentText > 140 then
                rowHeight = 68
            elseif #contentText > 75 then
                rowHeight = 58
            end

            local row = addControlFrame(rowHeight)

            local title = codeLabel(row, data.Title or "", 12, Theme.BrightText, 7)
            title.Position = UDim2.fromOffset(0, 0)
            title.Size = UDim2.new(1, 0, 0, 16)

            local body = codeLabel(row, contentText, 11, Theme.DimText, 7)
            body.Position = UDim2.fromOffset(0, 16)
            body.Size = UDim2.new(1, 0, 1, -16)
            body.TextWrapped = true
            body.TextYAlignment = Enum.TextYAlignment.Top

            local object = {}
            function object:Set(nextData)
                if type(nextData) == "table" then
                    if nextData.Title ~= nil then
                        safeSet(title, "Text", tostring(nextData.Title))
                    end
                    if nextData.Content ~= nil then
                        safeSet(body, "Text", tostring(nextData.Content))
                    end
                else
                    safeSet(body, "Text", tostring(nextData or ""))
                end
            end

            return object
        end

        function tab:CreateButton(data)
            data = data or {}

            -- Legacy scripts used dedicated Hide UI buttons. The UI keybind in
            -- Settings replaces them, so suppress those buttons automatically.
            local requestedName = tostring(data.Name or data.Text or "Button")
            local normalizedName = string.lower(requestedName)
            normalizedName = normalizedName:gsub("%s+", " ")

            local legacyUIButtons = {
                ["hide ui"] = true,
                ["toggle ui"] = true,
                ["hide/show ui"] = true,
                ["show/hide ui"] = true,
                ["hide / show ui"] = true,
                ["show / hide ui"] = true,
            }

            if legacyUIButtons[normalizedName] then
                local hiddenObject = {}
                function hiddenObject:Set(_value) end
                function hiddenObject:SetText(_value) end
                function hiddenObject:Get() return false end
                return hiddenObject
            end

            local row = addControlFrame(24)

            local buttonControl = create("TextButton", {
                Position = UDim2.fromOffset(0, 1),
                Size = UDim2.new(1, 0, 1, -2),
                BackgroundColor3 = Theme.Element,
                BorderColor3 = Theme.BorderDark,
                BorderSizePixel = 1,
                AutoButtonColor = false,
                Font = Enum.Font.Code,
                Text = tostring(data.Name or data.Text or "Button"),
                TextColor3 = Theme.Text,
                TextSize = 11,
                ZIndex = 7,
                Parent = row,
            })
            setHover(buttonControl, Theme.Element, Theme.ElementHover)

            buttonControl.MouseButton1Click:Connect(function()
                safeCallback(data.Callback)
            end)

            local object = {
                Button = buttonControl,
            }

            function object:Set(value)
                buttonControl.Text = tostring(value or "")
            end

            function object:SetText(value)
                buttonControl.Text = tostring(value or "")
            end

            return object
        end

        function tab:CreateToggle(data)
            data = data or {}

            local row = addControlFrame(18)
            local state = data.CurrentValue == true
            local flag = data.Flag

            local hit = create("TextButton", {
                Size = UDim2.fromScale(1, 1),
                BackgroundTransparency = 1,
                BorderSizePixel = 0,
                AutoButtonColor = false,
                Text = "",
                ZIndex = 9,
                Parent = row,
            })

            local box = create("Frame", {
                Position = UDim2.fromOffset(2, 3),
                Size = UDim2.fromOffset(12, 12),
                BackgroundColor3 = Color3.fromRGB(15, 15, 15),
                BorderColor3 = Theme.BorderDark,
                BorderSizePixel = 1,
                ZIndex = 7,
                Parent = row,
            })
            create("UIStroke", { Color = Theme.Border, Thickness = 1, Parent = box })

            local fill = create("Frame", {
                AnchorPoint = Vector2.new(0.5, 0.5),
                Position = UDim2.fromScale(0.5, 0.5),
                Size = state and UDim2.new(1, -4, 1, -4) or UDim2.fromOffset(0, 0),
                BackgroundColor3 = Theme.Accent,
                BackgroundTransparency = state and 0 or 1,
                BorderSizePixel = 0,
                Visible = true,
                ZIndex = 9,
                Parent = box,
            })
            table.insert(window.AccentObjects, fill)

            local label = codeLabel(row, data.Name or data.Text or "Toggle", 12, state and Theme.BrightText or Theme.DimText, 7)
            label.Position = UDim2.fromOffset(22, 0)
            label.Size = UDim2.new(1, -22, 1, 0)
            label.TextTruncate = Enum.TextTruncate.AtEnd

            local object = {}
            local toggleGeneration = 0

            local function apply(value, invokeCallback, restoring)
                state = value == true
                toggleGeneration += 1
                local generation = toggleGeneration

                motionTween(
                    fill,
                    Motion.Toggle,
                    Enum.EasingStyle.Back,
                    Enum.EasingDirection.Out,
                    {
                        Size = state and UDim2.new(1, -4, 1, -4) or UDim2.fromOffset(0, 0),
                        BackgroundTransparency = state and 0 or 1,
                    }
                )
                motionTween(
                    label,
                    Motion.Toggle,
                    Enum.EasingStyle.Quad,
                    Enum.EasingDirection.Out,
                    {TextColor3 = state and Theme.BrightText or Theme.DimText}
                )

                if not state then
                    task.delay(Motion.Toggle + 0.02, function()
                        if generation == toggleGeneration and not state and fill.Parent then
                            fill.Size = UDim2.fromOffset(0, 0)
                            fill.BackgroundTransparency = 1
                        end
                    end)
                end

                if flag then
                    PuckUI.Flags[flag] = state
                end

                if invokeCallback then
                    if restoring and type(data.Callback)=="function" then data.Callback(state)
                    else safeCallback(data.Callback, state) end
                end
            end

            function object:Set(value)
                apply(value, true)
            end
            function object:_SetConfig(value) apply(value,true,true) end

            function object:Get()
                return state
            end

            hit.MouseButton1Click:Connect(function()
                apply(not state, true)
            end)

            if flag then
                PuckUI.Flags[flag] = state
            end

            window:_RegisterConfigControl(tab, data, object)
            return object
        end

        function tab:CreateDropdown(data)
            data = data or {}

            local row = addControlFrame(40)
            local label = codeLabel(row, data.Name or "Dropdown", 12, Theme.Text, 7)
            label.Size = UDim2.new(1, 0, 0, 16)

            local options = {}
            for _, option in ipairs(data.Options or {}) do
                table.insert(options, option)
            end

            local current = normalizeDropdownValue(data.CurrentOption)
            if current == nil then
                current = options[1]
            end

            local selector = create("TextButton", {
                Position = UDim2.fromOffset(0, 18),
                Size = UDim2.new(1, 0, 0, 20),
                BackgroundColor3 = Theme.Element,
                BorderColor3 = Theme.BorderDark,
                BorderSizePixel = 1,
                AutoButtonColor = false,
                Font = Enum.Font.Code,
                Text = "  " .. tostring(current or "Select..."),
                TextColor3 = Theme.Text,
                TextSize = 11,
                TextXAlignment = Enum.TextXAlignment.Left,
                ZIndex = 8,
                Parent = row,
            })
            setHover(selector, Theme.Element, Theme.ElementHover)

            local arrow = codeLabel(selector, "v", 10, Theme.DimText, 9)
            arrow.AnchorPoint = Vector2.new(1, 0)
            arrow.Position = UDim2.new(1, -3, 0, 0)
            arrow.Size = UDim2.fromOffset(12, 20)
            arrow.TextXAlignment = Enum.TextXAlignment.Center

            local object = {}
            local flag = data.Flag
            local popup = nil
            local blocker = nil
            local popupGeneration = 0
            local popupOpensUpward = false
            local popupTargetPosition = nil
            local popupTargetHeight = 0

            local function apply(value, invokeCallback, restoring)
                if value == nil then
                    return
                end

                current = value
                selector.Text = "  " .. tostring(current)

                if flag then
                    PuckUI.Flags[flag] = current
                end

                if invokeCallback then
                    if restoring and type(data.Callback)=="function" then data.Callback({current})
                    else safeCallback(data.Callback, {current}) end
                end
            end

            local function closePopup()
                popupGeneration += 1
                local generation = popupGeneration
                local oldPopup = popup
                popup = nil

                if blocker then
                    blocker:Destroy()
                    blocker = nil
                end

                motionTween(
                    arrow,
                    Motion.Popup,
                    Enum.EasingStyle.Quad,
                    Enum.EasingDirection.Out,
                    {Rotation = 0, TextColor3 = Theme.DimText}
                )

                if oldPopup and oldPopup.Parent then
                    local targetPosition = oldPopup.Position
                    if popupOpensUpward then
                        targetPosition = UDim2.fromOffset(
                            oldPopup.Position.X.Offset,
                            oldPopup.Position.Y.Offset + oldPopup.AbsoluteSize.Y
                        )
                    end

                    motionTween(
                        oldPopup,
                        Motion.Popup,
                        Enum.EasingStyle.Quad,
                        Enum.EasingDirection.In,
                        {
                            Size = UDim2.fromOffset(oldPopup.Size.X.Offset, 1),
                            Position = targetPosition,
                            BackgroundTransparency = 1,
                        }
                    )

                    task.delay(Motion.Popup + 0.02, function()
                        if oldPopup and oldPopup.Parent then
                            oldPopup:Destroy()
                        end
                    end)
                end

                if window.OpenPopup == object then
                    window.OpenPopup = nil
                end
            end

            function object:Close()
                closePopup()
            end

            local function openPopup()
                if window.OpenPopup and window.OpenPopup ~= object then
                    window.OpenPopup:Close()
                end

                closePopup()

                local selectorPosition = selector.AbsolutePosition
                local selectorSize = selector.AbsoluteSize
                local itemHeight = window.ResolvedLayout == "Phone" and 28 or 20
                local maxVisible = tonumber(data.MaxVisible) or (window.ResolvedLayout == "Phone" and 6 or 8)
                local visibleCount = math.min(#options, maxVisible)
                local menuHeight = math.max(itemHeight + 2, visibleCount * itemHeight + 2)

                local viewport = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1920, 1080)
                local menuY = selectorPosition.Y + selectorSize.Y + 1
                popupOpensUpward = false

                if menuY + menuHeight > viewport.Y - 6 then
                    menuY = selectorPosition.Y - menuHeight - 1
                    popupOpensUpward = true
                end

                popupTargetPosition = UDim2.fromOffset(selectorPosition.X, menuY)
                popupTargetHeight = menuHeight

                blocker = create("TextButton", {
                    Size = UDim2.fromScale(1, 1),
                    BackgroundTransparency = 1,
                    BorderSizePixel = 0,
                    AutoButtonColor = false,
                    Text = "",
                    ZIndex = 501,
                    Parent = popupLayer,
                })

                blocker.MouseButton1Click:Connect(closePopup)

                local popupWidth = math.max(80, selectorSize.X)
                local startY = popupOpensUpward and (menuY + menuHeight) or menuY

                popup = create("ScrollingFrame", {
                    Position = UDim2.fromOffset(selectorPosition.X, startY),
                    Size = UDim2.fromOffset(popupWidth, 1),
                    BackgroundColor3 = Color3.fromRGB(20, 20, 20),
                    BackgroundTransparency = 1,
                    BorderColor3 = Theme.Border,
                    BorderSizePixel = 1,
                    CanvasSize = UDim2.new(),
                    AutomaticCanvasSize = Enum.AutomaticSize.Y,
                    ScrollBarThickness = #options > maxVisible and 3 or 0,
                    ScrollBarImageColor3 = Color3.fromRGB(90, 90, 90),
                    ScrollingDirection = Enum.ScrollingDirection.Y,
                    ElasticBehavior = Enum.ElasticBehavior.Never,
                    ClipsDescendants = true,
                    ZIndex = 510,
                    Parent = popupLayer,
                })

                create("UIListLayout", {
                    SortOrder = Enum.SortOrder.LayoutOrder,
                    Padding = UDim.new(0, 0),
                    Parent = popup,
                })

                for index, value in ipairs(options) do
                    local optionButton = create("TextButton", {
                        LayoutOrder = index,
                        Size = UDim2.new(1, 0, 0, itemHeight),
                        BackgroundColor3 = value == current and Color3.fromRGB(38, 38, 38) or Color3.fromRGB(25, 25, 25),
                        BorderSizePixel = 0,
                        AutoButtonColor = false,
                        Font = Enum.Font.Code,
                        Text = "  " .. tostring(value),
                        TextColor3 = value == current and Theme.BrightText or Theme.Text,
                        TextSize = window.ResolvedLayout == "Phone" and 12 or 11,
                        TextXAlignment = Enum.TextXAlignment.Left,
                        ZIndex = 512,
                        Parent = popup,
                    })

                    setHover(
                        optionButton,
                        value == current and Color3.fromRGB(38, 38, 38) or Color3.fromRGB(25, 25, 25),
                        Theme.Element
                    )

                    optionButton.MouseButton1Click:Connect(function()
                        apply(value, true)
                        closePopup()
                    end)
                end

                popupGeneration += 1
                local generation = popupGeneration

                motionTween(
                    popup,
                    Motion.Popup,
                    Enum.EasingStyle.Quart,
                    Enum.EasingDirection.Out,
                    {
                        Position = popupTargetPosition,
                        Size = UDim2.fromOffset(popupWidth, popupTargetHeight),
                        BackgroundTransparency = 0,
                    }
                )
                motionTween(
                    arrow,
                    Motion.Popup,
                    Enum.EasingStyle.Quart,
                    Enum.EasingDirection.Out,
                    {Rotation = 180, TextColor3 = Theme.BrightText}
                )

                window.OpenPopup = object
            end

            selector.MouseButton1Click:Connect(function()
                if window.OpenPopup == object then
                    closePopup()
                else
                    openPopup()
                end
            end)

            function object:Set(value)
                apply(normalizeDropdownValue(value), true)
            end
            function object:_SetConfig(value) apply(normalizeDropdownValue(value),true,true) end

            function object:Get()
                return current
            end

            function object:Refresh(newOptions)
                closePopup()

                options = {}
                data.Options=newOptions or {}
                for _, option in ipairs(newOptions or {}) do
                    table.insert(options, option)
                end

                if current == nil or not table.find(options, current) then
                    current = options[1]
                    selector.Text = "  " .. tostring(current or "Select...")
                    if flag then
                        PuckUI.Flags[flag] = current
                    end
                end
            end

            if flag and current ~= nil then
                PuckUI.Flags[flag] = current
            end

            window:_RegisterConfigControl(tab, data, object)
            return object
        end

        function tab:CreateSlider(data)
            data = data or {}

            -- Sliders redesigned for Aztup format: thicker bar, value inside.
            local row = addControlFrame(34)
            local minimum = tonumber(data.Range and data.Range[1] or data.Min) or 0
            local maximum = tonumber(data.Range and data.Range[2] or data.Max) or 100
            local increment = tonumber(data.Increment) or 1
            local suffix = tostring(data.Suffix or "")

            local value = tonumber(data.CurrentValue or data.Value) or minimum
            value = math.clamp(value, minimum, maximum)

            local label = codeLabel(row, data.Name or "Slider", 11, Theme.DimText, 7)
            label.Size = UDim2.new(1, 0, 0, 14)

            local rail = create("Frame", {
                Position = UDim2.fromOffset(0, 18),
                Size = UDim2.new(1, 0, 0, 14),
                BackgroundColor3 = Theme.Element,
                BorderColor3 = Theme.BorderDark,
                BorderSizePixel = 1,
                Active = true,
                ZIndex = 7,
                Parent = row,
            })

            local fill = create("Frame", {
                Size = UDim2.new((value - minimum) / math.max(maximum - minimum, 1), 0, 1, 0),
                BackgroundColor3 = Theme.Accent,
                BorderSizePixel = 0,
                ZIndex = 8,
                Parent = rail,
            })
            table.insert(window.AccentObjects, fill)

            -- The value label is now placed inside the rail to mimic Aztup
            local valueLabel = codeLabel(rail, tostring(value) .. suffix, 11, Theme.BrightText, 9)
            valueLabel.Size = UDim2.fromScale(1, 1)
            valueLabel.TextXAlignment = Enum.TextXAlignment.Center

            local draggingSlider = false
            local flag = data.Flag
            local object = {}

            local function apply(nextValue, invokeCallback, restoring)
                nextValue = tonumber(nextValue)
                if not nextValue then
                    return
                end

                nextValue = math.clamp(nextValue, minimum, maximum)
                nextValue = math.floor(nextValue / increment + 0.5) * increment

                if increment < 1 then
                    local decimals = math.max(0, math.ceil(-math.log10(increment)))
                    local factor = 10 ^ decimals
                    nextValue = math.floor(nextValue * factor + 0.5) / factor
                end

                value = nextValue
                valueLabel.Text = tostring(value) .. suffix
                local targetFill = UDim2.new(
                    (value - minimum) / math.max(maximum - minimum, 1),
                    0,
                    1,
                    0
                )
                if draggingSlider then
                    fill.Size = targetFill
                else
                    motionTween(
                        fill,
                        Motion.Toggle,
                        Enum.EasingStyle.Quad,
                        Enum.EasingDirection.Out,
                        {Size = targetFill}
                    )
                end

                if flag then
                    PuckUI.Flags[flag] = value
                end

                if invokeCallback then
                    if restoring and type(data.Callback)=="function" then data.Callback(value)
                    else safeCallback(data.Callback, value) end
                end
            end

            local function fromPosition(x)
                local alpha = math.clamp(
                    (x - rail.AbsolutePosition.X) / math.max(rail.AbsoluteSize.X, 1),
                    0,
                    1
                )
                apply(minimum + (maximum - minimum) * alpha, true)
            end

            rail.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1
                    or input.UserInputType == Enum.UserInputType.Touch then
                    draggingSlider = true
                    fromPosition(input.Position.X)
                end
            end)

            UserInputService.InputChanged:Connect(function(input)
                if draggingSlider and (
                    input.UserInputType == Enum.UserInputType.MouseMovement
                    or input.UserInputType == Enum.UserInputType.Touch
                ) then
                    fromPosition(input.Position.X)
                end
            end)

            UserInputService.InputEnded:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1
                    or input.UserInputType == Enum.UserInputType.Touch then
                    draggingSlider = false
                end
            end)

            function object:Set(nextValue)
                apply(nextValue, true)
            end
            function object:_SetConfig(value) apply(value,true,true) end

            function object:Get()
                return value
            end

            if flag then
                PuckUI.Flags[flag] = value
            end

            window:_RegisterConfigControl(tab, data, object)
            return object
        end

        function tab:CreateInput(data)
            data = data or {}

            local row = addControlFrame(40)

            local label = codeLabel(row, data.Name or "Input", 11, Theme.Text, 7)
            label.Size = UDim2.new(1, 0, 0, 16)

            local box = create("TextBox", {
                Position = UDim2.fromOffset(0, 18),
                Size = UDim2.new(1, 0, 0, 20),
                BackgroundColor3 = Theme.Element,
                BorderColor3 = Theme.BorderDark,
                BorderSizePixel = 1,
                ClearTextOnFocus = false,
                Font = Enum.Font.Code,
                Text = tostring(data.CurrentValue or ""),
                PlaceholderText = tostring(data.PlaceholderText or ""),
                TextColor3 = Theme.Text,
                PlaceholderColor3 = Theme.DimText,
                TextSize = 11,
                TextXAlignment = Enum.TextXAlignment.Left,
                ZIndex = 8,
                Parent = row,
            })

            create("UIPadding", {
                PaddingLeft = UDim.new(0, 6),
                PaddingRight = UDim.new(0, 6),
                Parent = box,
            })

            local current = box.Text
            local flag = data.Flag
            local object = {}

            local function apply(value, invokeCallback, restoring)
                current = tostring(value or "")
                box.Text = current

                if flag then
                    PuckUI.Flags[flag] = current
                end

                if invokeCallback then
                    if restoring and type(data.Callback)=="function" then data.Callback(current)
                    else safeCallback(data.Callback, current) end
                end
            end

            box.FocusLost:Connect(function()
                current = box.Text

                if flag then
                    PuckUI.Flags[flag] = current
                end

                safeCallback(data.Callback, current)

                if data.RemoveTextAfterFocusLost then
                    box.Text = ""
                end
            end)

            function object:Set(value)
                apply(value, true)
            end
            function object:_SetConfig(value) apply(value,true,true) end

            function object:Get()
                return current
            end

            if flag then
                PuckUI.Flags[flag] = current
            end

            window:_RegisterConfigControl(tab, data, object)
            return object
        end

        function tab:CreateKeybind(data)
            data = data or {}

            local row = addControlFrame(40)

            local label = codeLabel(row, data.Name or "UI Toggle Keybind", 11, Theme.Text, 7)
            label.Size = UDim2.new(1, 0, 0, 16)

            local bindButton = create("TextButton", {
                Position = UDim2.fromOffset(0, 18),
                Size = UDim2.new(1, 0, 0, 20),
                BackgroundColor3 = Theme.Element,
                BorderColor3 = Theme.BorderDark,
                BorderSizePixel = 1,
                AutoButtonColor = false,
                Font = Enum.Font.Code,
                Text = "",
                TextColor3 = Theme.Text,
                TextSize = 11,
                ZIndex = 8,
                Parent = row,
            })
            create("UIStroke", {Color = Theme.Border, Thickness = 1, Parent = bindButton})
            setHover(bindButton, Theme.Element, Theme.ElementHover)

            local object = {
                Button = bindButton,
                Callback = data.Callback,
                CurrentKey = window.ToggleKeyName,
                Capturing = false,
            }

            function object:_SetKeyName(keyName)
                self.CurrentKey = tostring(keyName or "K")
                self.Capturing = false
                bindButton.Text = "[ " .. self.CurrentKey .. " ]"
                bindButton.TextColor3 = Theme.Text
            end

            function object:Set(value)
                local previous = window.ToggleKeyName
                if window:SetToggleKey(value) then
                    self:_SetKeyName(window.ToggleKeyName)
                    if previous ~= window.ToggleKeyName then
                        safeCallback(self.Callback, window.ToggleKeyName)
                    end
                    return true
                end
                return false
            end

            function object:Get()
                return window.ToggleKeyName
            end

            function object:CancelCapture()
                if SharedUIState.CapturingControl == self then
                    SharedUIState.CapturingControl = nil
                    SharedUIState.CapturingWindow = nil
                end
                self:_SetKeyName(window.ToggleKeyName)
            end

            bindButton.MouseButton1Click:Connect(function()
                local previousControl = SharedUIState.CapturingControl
                if previousControl and previousControl ~= object and previousControl.CancelCapture then
                    previousControl:CancelCapture()
                end

                window:ClosePopup()
                SharedUIState.CapturingWindow = window
                SharedUIState.CapturingControl = object
                object.Capturing = true
                bindButton.Text = "[ press a key... ]"
                bindButton.TextColor3 = Theme.Accent
            end)

            object:_SetKeyName(window.ToggleKeyName)
            table.insert(window.KeybindDisplays, object)

            return object
        end

        button.MouseEnter:Connect(function()
            if window.CurrentTab ~= tab and button.Parent then
                motionTween(
                    button,
                    Motion.Hover,
                    Enum.EasingStyle.Quad,
                    Enum.EasingDirection.Out,
                    {TextColor3 = Theme.BrightText}
                )
            end
        end)

        button.MouseLeave:Connect(function()
            if window.CurrentTab ~= tab and button.Parent then
                motionTween(
                    button,
                    Motion.Hover,
                    Enum.EasingStyle.Quad,
                    Enum.EasingDirection.Out,
                    {TextColor3 = Theme.Text}
                )
            end
        end)

        button.MouseButton1Click:Connect(function()
            window:SelectTab(tab)
        end)

        table.insert(self.Tabs, tab)

        -- Shared interface controls are injected into every Settings tab.
        if string.lower(tab.Name) == "settings"
            and settings.DisableBuiltInResponsiveUI ~= true then

            tab:CreateSection("Interface")

            if settings.DisableBuiltInUIKeybind ~= true then
                tab:CreateKeybind({
                    Name = "UI Toggle Keybind",
                    Callback = function(keyName)
                        PuckUI:Notify({
                            Title = "UI Keybind",
                            Content = "All PuckAFK UIs now use " .. tostring(keyName),
                            Duration = 2.5,
                        })
                    end,
                })
            end

            tab:CreateDropdown({
                Name = "UI Layout",
                Options = {"Auto", "Desktop", "Phone"},
                CurrentOption = {normalizeLayoutMode(SharedUIState.LayoutMode)},
                NoConfig = true,
                Callback = function(option)
                    local selected = normalizeDropdownValue(option)
                    window:SetLayoutMode(selected)
                end,
            })

            tab:CreateSlider({
                Name = "UI Size",
                Range = {75, 125},
                Increment = 5,
                CurrentValue = math.clamp(tonumber(SharedUIState.UIScalePercent) or 100, 75, 125),
                Suffix = "%",
                NoConfig = true,
                Callback = function(value)
                    window:SetUIScalePercent(value)
                end,
            })

            window.DeviceStatusLabel = tab:CreateLabel("Detecting display...")
            if settings.DisableBuiltInUIKeybind ~= true then
                tab:CreateLabel("Click the key box, then press any key. Escape cancels.")
            end
        end

        if string.lower(tab.Name) == "settings"
            and settings.DisableBuiltInConfigs ~= true
            and not self._CreatingConfigTab then
            task.defer(function()
                if self.ScreenGui and self.ScreenGui.Parent then
                    self:_EnsureConfigTab()
                end
            end)
        end

        if #self.Tabs == 1 then
            task.defer(function()
                if button.Parent then
                    tabBar.CanvasPosition = Vector2.new(0, 0)
                    self:SelectTab(tab)
                end
            end)
        end

        task.defer(function()
            if window.ScreenGui and window.ScreenGui.Parent then
                window:ApplyResponsiveLayout()
            end
        end)

        return tab
    end

    function window:_EnsureConfigTab()
        if self._ConfigTab or self._CreatingConfigTab or not config.Enabled then
            return self._ConfigTab
        end

        self._CreatingConfigTab = true
        local tab = self:CreateTab("Configs")
        self._CreatingConfigTab = false
        self._ConfigTab = tab

        tab:CreateSection("Profiles")

        config.StatusLabel = tab:CreateLabel(
            config.Persistent
                and ("Persistent profiles available • " .. config.Selected)
                or ("Session-only profiles • " .. config.Selected)
        )
        if not config.Persistent then
            tab:CreateParagraph({
                Title = "Executor has no persistent file storage",
                Content = "Profiles can be saved during this session, but will not survive executor restart. Use JSON export/import to transfer them manually; nothing is uploaded.",
                Height = 72,
            })
        end

        config.ProfilesDropdown = tab:CreateDropdown({
            Name = "Config Profile",
            Options = self:_ListConfigProfiles(),
            CurrentOption = {config.Selected},
            NoConfig = true,
            Callback = function(option)
                local value = normalizeDropdownValue(option)
                if value~=nil then
                    local name=cleanName(value)
                    if not name then return end
                    config.Highlighted=name
                    if config.ProfileInput and config.ProfileInput.Set then config.ProfileInput:Set(name) end
                    setConfigStatus("Highlighted • "..name.." | Active • "..config.Selected)
                end
            end,
        })

        config.ProfileInput = tab:CreateInput({
            Name = "Profile Name",
            CurrentValue = config.Selected,
            PlaceholderText = "default",
            NoConfig = true,
            Callback = function(value)
                config.PendingProfile = value
            end,
        })

        tab:CreateButton({
            Name = "Save / Create Profile",
            Callback = function()
                local profile=(config.ProfileInput and config.ProfileInput:Get()) or config.Highlighted or config.Selected
                if not self:_WriteConfig(profile,true,true) then return end

                if config.ProfilesDropdown and config.ProfilesDropdown.Refresh then
                    config.ProfilesDropdown:Refresh(self:_ListConfigProfiles())
                    config.ProfilesDropdown:Set(config.Selected)
                end
            end,
        })

        tab:CreateButton({
            Name = "Load Selected Profile",
            Callback = function()
                self:_ReadConfig(config.Highlighted or config.Selected,true)
            end,
        })

        tab:CreateButton({
            Name = "Refresh Profiles",
            Callback = function()
                if config.ProfilesDropdown and config.ProfilesDropdown.Refresh then
                    config.ProfilesDropdown:Refresh(self:_ListConfigProfiles())
                    config.ProfilesDropdown:Set(config.Selected)
                end
                setConfigStatus("Profiles refreshed")
            end,
        })

        tab:CreateButton({
            Name = "Delete Selected Profile",
            Callback = function()
                local deleted = config.Highlighted or config.Selected
                if self:_DeleteConfig(deleted) then
                    if config.ProfilesDropdown and config.ProfilesDropdown.Refresh then
                        config.ProfilesDropdown:Refresh(self:_ListConfigProfiles())
                        config.ProfilesDropdown:Set(config.Selected)
                    end
                    if config.ProfileInput and config.ProfileInput.Set then
                        config.ProfileInput:Set(config.Selected)
                    end
                    PuckUI:Notify({
                        Title = "Configs",
                        Content = "Deleted " .. tostring(deleted),
                        Duration = 2,
                    })
                end
            end,
        })

        tab:CreateSection("Manual Export & Import")
        tab:CreateLabel("Exports may include personal values stored in script settings.")
        tab:CreateButton({
            Name = "Export Profile JSON",
            Callback = function()
                local encoded = jsonEncode({
                    Version = 2, ConfigId = config.Id,
                    Profile = config.Selected, Values = self:_SnapshotConfigValues(),
                })
                if not encoded then
                    setConfigStatus("Export failed • invalid JSON data")
                    return
                end
                local clipboard = type(setclipboard) == "function" and setclipboard
                    or (type(toclipboard) == "function" and toclipboard or nil)
                if clipboard and pcall(clipboard, encoded) then
                    setConfigStatus("JSON copied • " .. config.Selected)
                else
                    print("[PuckAFK Config JSON] " .. encoded)
                    setConfigStatus("No clipboard API • JSON printed to executor console")
                end
            end,
        })
        local importInput = tab:CreateInput({
            Name = "Import JSON", PlaceholderText = "Paste a PuckAFK config export",
            CurrentValue = "", NoConfig = true,
        })
        tab:CreateButton({
            Name = "Import JSON Profile",
            Callback = function()
                local encoded = importInput and importInput:Get() or ""
                local parsed = jsonDecode(encoded)
                if type(parsed) ~= "table" or type(parsed.Values) ~= "table" then
                    setConfigStatus("Invalid JSON profile")
                    return
                end
                if parsed.ConfigId ~= nil and parsed.ConfigId ~= config.Id then
                    setConfigStatus("Wrong game config • " .. tostring(parsed.ConfigId))
                    return
                end
                local converted=validateProfile(parsed)
                local proposed=cleanName(parsed.Profile or config.Selected)
                if not converted or not proposed then setConfigStatus("Invalid or incompatible profile");return end
                if not self:_ApplyConfigValues(converted.Values) then setConfigStatus("Import failed • automatic saving paused");return end
                config.ImportValues=converted.Values
                local saved=self:_WriteConfig(proposed,false,true)
                config.ImportValues=nil
                if not saved then config.AutoSaveBlocked=true;setConfigStatus("Imported into session • save not verified");return end
                if config.ProfilesDropdown and config.ProfilesDropdown.Refresh then
                    config.ProfilesDropdown:Refresh(self:_ListConfigProfiles())
                    config.ProfilesDropdown:Set(proposed)
                end
                setConfigStatus(config.Persistent and "JSON imported • profile saved if writable"
                    or "JSON imported • session only")
            end,
        })

        tab:CreateSection("Automation")

        tab:CreateToggle({
            Name = "Auto Save",
            CurrentValue = config.AutoSave,
            NoConfig = true,
            Callback = function(value)
                config.AutoSave = value == true
                self:_SaveConfigMeta()
                if config.AutoSave and not config.AutoSaveBlocked then
                    self:_WriteConfig(config.Selected, false)
                end
                setConfigStatus(
                    config.AutoSave
                        and ("Auto Save ON • " .. config.Selected)
                        or "Auto Save OFF"
                )
            end,
        })

        tab:CreateToggle({
            Name = "Auto Load",
            CurrentValue = config.AutoLoad,
            NoConfig = true,
            Callback = function(value)
                config.AutoLoad = value == true
                self:_SaveConfigMeta()
                setConfigStatus(
                    config.AutoLoad
                        and ("Auto Load ON • " .. config.Selected)
                        or "Auto Load OFF"
                )
            end,
        })

        tab:CreateButton({
            Name="Restore Recommended Defaults",
            Callback=function()
                if not config.Ready or config.Applying or config.PendingRestores>0 then return end
                if self:_ApplyConfigValues({}) then
                    config.AutoSaveBlocked=true
                    setConfigStatus("Defaults restored • save explicitly to replace profile")
                else
                    setConfigStatus("Defaults partially restored • automatic saving paused")
                end
            end,
        })
        tab:CreateLabel("Auto Load restores the selected profile next run.")
        tab:CreateLabel("Auto Save writes changes after you adjust any saved control.")

        if next(config.LoadedValues) ~= nil and config.AutoLoad then
            task.defer(function()
                PuckUI:Notify({
                    Title = "Configs",
                    Content = "Auto-loaded " .. config.Selected,
                    Duration = 2.5,
                })
            end)
        end

        return tab
    end

    close.MouseEnter:Connect(function()
        if close.Parent then
            motionTween(close, Motion.Hover, Enum.EasingStyle.Quad, Enum.EasingDirection.Out, {
                TextColor3 = Theme.Danger,
            })
        end
    end)

    close.MouseLeave:Connect(function()
        if close.Parent then
            motionTween(close, Motion.Hover, Enum.EasingStyle.Quad, Enum.EasingDirection.Out, {
                TextColor3 = Theme.DimText,
            })
        end
    end)

    minimize.MouseEnter:Connect(function()
        if minimize.Parent then
            motionTween(minimize, Motion.Hover, Enum.EasingStyle.Quad, Enum.EasingDirection.Out, {
                TextColor3 = Theme.BrightText,
            })
        end
    end)

    minimize.MouseLeave:Connect(function()
        if minimize.Parent and not window.WindowAnimating then
            motionTween(minimize, Motion.Hover, Enum.EasingStyle.Quad, Enum.EasingDirection.Out, {
                TextColor3 = Theme.DimText,
            })
        end
    end)

    close.MouseButton1Click:Connect(function()
        window:ClosePopup()
        window.VisibilityAnimationGeneration += 1
        motionTween(
            main,
            Motion.Visibility,
            Enum.EasingStyle.Quad,
            Enum.EasingDirection.In,
            {GroupTransparency = 1}
        )
        if shadow.Visible then
            motionTween(
                shadow,
                Motion.Visibility,
                Enum.EasingStyle.Quad,
                Enum.EasingDirection.In,
                {BackgroundTransparency = 1}
            )
        end

        task.delay(Motion.Visibility, function()
            if window.CloseCallback then
                window.CloseCallback()
            else
                window:Destroy()
            end
        end)
    end)

    minimize.MouseButton1Click:Connect(function()
        if window.WindowAnimating then
            return
        end

        window:ClosePopup()
        window.WindowAnimationGeneration += 1
        local generation = window.WindowAnimationGeneration
        window.WindowAnimating = true
        window.Minimized = not window.Minimized

        local miniHeight = window.ResolvedLayout == "Phone" and 34 or 27

        if window.Minimized then
            minimize.Text = "+"
            motionTween(
                minimize,
                Motion.Window,
                Enum.EasingStyle.Quart,
                Enum.EasingDirection.Out,
                {TextColor3 = Theme.BrightText, Rotation = 180}
            )

            shadow.Visible = window.Visible ~= false
            motionTween(
                shadow,
                Motion.Window * 0.8,
                Enum.EasingStyle.Quad,
                Enum.EasingDirection.In,
                {
                    Size = UDim2.fromOffset(window.FullSize.X.Offset, miniHeight),
                    BackgroundTransparency = 1,
                }
            )
            motionTween(
                main,
                Motion.Window,
                Enum.EasingStyle.Quart,
                Enum.EasingDirection.Out,
                {Size = UDim2.fromOffset(window.FullSize.X.Offset, miniHeight)}
            )

            task.delay(Motion.Window * 0.82, function()
                if generation ~= window.WindowAnimationGeneration or not window.Minimized then
                    return
                end

                tabBar.Visible = false
                accentTop.Visible = false
                tabSeparatorDark.Visible = false
                tabSeparator.Visible = false
                columnsHost.Visible = false
            end)

            task.delay(Motion.Window + 0.025, function()
                if generation ~= window.WindowAnimationGeneration or not window.Minimized then
                    return
                end
                shadow.Visible = false
                window.WindowAnimating = false
                window:ClampToViewport(6, "Current")
            end)
        else
            -- Clamp using the future full size before the expansion starts so the
            -- window never animates off-screen and then jumps back afterward.
            window:ClampToViewport(
                window.ResolvedLayout == "Phone" and 6 or 8,
                "Expanded"
            )

            tabBar.Visible = true
            accentTop.Visible = true
            tabSeparatorDark.Visible = true
            tabSeparator.Visible = true
            columnsHost.Visible = true

            if window.CurrentTab and window.CurrentTab.Container then
                window.CurrentTab.Container.Visible = true
            end

            shadow.Visible = window.Visible ~= false
            shadow.BackgroundTransparency = 1
            shadow.Size = UDim2.fromOffset(window.FullSize.X.Offset, miniHeight)

            minimize.Text = "-"
            minimize.Rotation = 180

            motionTween(
                minimize,
                Motion.Window,
                Enum.EasingStyle.Quart,
                Enum.EasingDirection.Out,
                {TextColor3 = Theme.DimText, Rotation = 0}
            )
            motionTween(
                shadow,
                Motion.Window,
                Enum.EasingStyle.Quart,
                Enum.EasingDirection.Out,
                {
                    Size = window.FullSize,
                    BackgroundTransparency = 0.5,
                }
            )
            motionTween(
                main,
                Motion.Window,
                Enum.EasingStyle.Quart,
                Enum.EasingDirection.Out,
                {Size = window.FullSize}
            )

            task.delay(Motion.Window + 0.03, function()
                if generation ~= window.WindowAnimationGeneration or window.Minimized then
                    return
                end

                window.WindowAnimating = false
                window:ClampToViewport(
                    window.ResolvedLayout == "Phone" and 6 or 8,
                    "Expanded"
                )
            end)
        end
    end)

    -- Dynamic key capture + hide/show handling.
    UserInputService.InputBegan:Connect(function(input, processed)
        local capturingWindow = SharedUIState.CapturingWindow

        if capturingWindow then
            -- Only the window that owns the active capture consumes the key.
            if capturingWindow ~= window then
                return
            end

            if input.UserInputType ~= Enum.UserInputType.Keyboard then
                return
            end

            local control = SharedUIState.CapturingControl

            if input.KeyCode == Enum.KeyCode.Escape then
                SharedUIState.SuppressToggleUntil = os.clock() + 0.25
                SharedUIState.CapturingWindow = nil
                SharedUIState.CapturingControl = nil

                if control and control.CancelCapture then
                    control:CancelCapture()
                end
                return
            end

            if input.KeyCode ~= Enum.KeyCode.Unknown then
                local keyName = input.KeyCode.Name

                -- Prevent this same keypress being treated as the newly-set
                -- hide/show shortcut by another loaded PuckUI callback.
                SharedUIState.SuppressToggleUntil = os.clock() + 0.30
                SharedUIState.CapturingWindow = nil
                SharedUIState.CapturingControl = nil

                window:SetToggleKey(input.KeyCode)

                if control then
                    control:_SetKeyName(keyName)
                    safeCallback(control.Callback, keyName)
                end
            end

            return
        end

        if os.clock() < (SharedUIState.SuppressToggleUntil or 0) then
            return
        end

        if processed then
            return
        end

        if input.UserInputType == Enum.UserInputType.Keyboard
            and input.KeyCode == window.ToggleKeyCode then
            window:Toggle()
        end
    end)

    window:ApplyResponsiveLayout()

    -- Explicit completion is opt-in for migrated scripts. Old callers keep
    -- the existing quiet-period fallback, so their startup remains compatible.
    function window:IsConfigReady()
        if not config.Enabled then return true end
        return config.Ready and not config.Applying and config.PendingRestores==0 and not config.Closing
    end
    function window:FinalizeConfig(timeout)
        if not config.Enabled then return true end
        if config.Closing then return false end
        config.Finalized=true
        local deadline=os.clock()+math.clamp(tonumber(timeout) or 5,0,15)
        while config.PendingRestores>0 or config.Applying do
            if config.Closing or os.clock()>=deadline then return false end
            task.wait(0.03)
        end
        return not config.Closing
    end
    function window:WaitForConfigReady(timeout)
        if not config.Enabled then return true end
        local deadline=os.clock()+math.clamp(tonumber(timeout) or 5,0,15)
        while not self:IsConfigReady() do
            if config.Closing or os.clock()>=deadline then return false end
            task.wait(0.03)
        end
        return true
    end

    -- Do not save while registered controls or their restoration callbacks are incomplete.
    task.spawn(function()
        task.wait(1)
        if not config.Enabled then return end
        while not config.Closing and window.ScreenGui and window.ScreenGui.Parent do
            if not config.Ready and not config.Applying and config.PendingRestores==0
                and (config.Finalized or (not config.ExplicitFinalize and os.clock()-config.LastRegisteredAt>=0.5)) then
                config.Ready=true
                config.LastFingerprint=window:_ConfigFingerprint()
                if config.AutoSave and not config.AutoSaveBlocked and not config.ProfileExisted
                    and not readProfile(config.Selected) and not anyCopy(configFilePath(config.Selected)) then
                    if window:_WriteConfig(config.Selected,false) then config.ProfileExisted=true
                    else config.LastFingerprint=nil end
                end
                if config.AutoSaveBlocked then setConfigStatus("Saved profile protected • load or save explicitly") end
            end
            if config.Ready and config.AutoSave and not config.AutoSaveBlocked and not config.Applying and config.PendingRestores==0 then
                local fingerprint=window:_ConfigFingerprint()
                if fingerprint~="" and fingerprint~=config.LastFingerprint
                    and (not config.LastFailedSaveAt or os.clock()-config.LastFailedSaveAt>=15) then
                    window:_WriteConfig(config.Selected,false)
                end
            end
            task.wait(0.5)
        end
    end)

    return window
end

return PuckUI
