--[[
  Clauded - Universal Aimbot (formerly Wrench.lua)
  Luau, executor environment, single file. Run: loadstring(readfile("Clauded.lua"))()

  Executor APIs used (every one is feature-detected, a missing one gates its feature visibly):
    Drawing            ESP, boxes, head dot, snapline, FOV circles, radar, crosshair (Triangle is also needed for off-screen arrows)
    mousemoverel       "Mouse" aim method, Soft Aim (falls back to camera nudging), Recoil compensation
    mouse1click        Triggerbot
    getcustomasset     title-bar logo from "Clauded_logo.png" in the executor workspace (drawn fallback if absent)
    gethui             GUI parent (falls back to CoreGui, then PlayerGui)
    writefile/readfile/isfile/isfolder/makefolder/listfiles/delfile   configs, autoload, per-game profiles
    setclipboard / getclipboard   config export / import (export falls back to the paste box)
    request / http_request / syn.request / game:HttpGet   server list for Server hop
    getgenv            re-execute unloads the previous instance

  Sources of truth in this file:
    * public Roblox API: Camera, Humanoid, ForceField, Tool, Lighting, RaycastParams, UserInputService,
      TeleportService, VirtualUser, Stats, rig part names
    * executor API names above: ASSUMED from common executor behaviour, not verified on your executor
    * numeric defaults (smoothing, velocity filter, trigger delays, head distance, recoil pull, fullbright values,
      radar and arrow sizes, crosshair and panel sizes, panel offsets, theme colors): my starting values, UNCALIBRATED
    * whether a given game marks spawn protection with a ForceField, or lets you teleport without rubber-banding,
      is UNKNOWN per game
    * config folder stays "Wrench" and the unload key stays "WrenchUnload" on purpose, so old configs still load
      and re-running over an old Wrench.lua instance still unloads it
]]

local K = {} -- holds most script-level names: Luau allows only 200 top-level locals per script
local genv = (type(getgenv) == "function" and getgenv()) or _G
if genv.WrenchUnload then pcall(genv.WrenchUnload) end

---------------------------------------------------------------------------------------------
-- Services / environment
---------------------------------------------------------------------------------------------
K.Players = game:GetService("Players")
K.RunService = game:GetService("RunService")
K.UIS = game:GetService("UserInputService")
K.HttpService = game:GetService("HttpService")
K.Stats = game:GetService("Stats")
K.CoreGui = game:GetService("CoreGui")
K.Lighting = game:GetService("Lighting")
K.TeleportService = game:GetService("TeleportService")
K.LocalPlayer = K.Players.LocalPlayer

K.okVU, K.VirtualUser = pcall(function()
	return game:GetService("VirtualUser")
end)
if not K.okVU then
	K.VirtualUser = nil
end

function K.probe(fn)
	local ok, v = pcall(fn)
	return ok and v or false
end

K.HAS_DRAWING = K.probe(function()
	local d = Drawing.new("Line")
	d:Remove()
	return true
end)
K.HAS_TRIANGLE = K.HAS_DRAWING and K.probe(function()
	local d = Drawing.new("Triangle")
	d:Remove()
	return true
end)
K.HAS_MOUSEMOVE = type(mousemoverel) == "function"
K.HAS_CLICK = type(mouse1click) == "function"
K.HAS_FS = type(writefile) == "function" and type(readfile) == "function"
	and type(isfolder) == "function" and type(makefolder) == "function"
	and type(listfiles) == "function" and type(isfile) == "function"
K.HAS_DELFILE = type(delfile) == "function"
K.HAS_SETCLIP = type(setclipboard) == "function"
K.HAS_GETCLIP = type(getclipboard) == "function"
K.HttpRequest = (type(request) == "function" and request)
	or (type(http_request) == "function" and http_request)
	or (type(syn) == "table" and type(syn.request) == "function" and syn.request)
	or nil
K.HAS_HTTPGET = K.probe(function()
	return type(game.HttpGet) == "function"
end)
K.HAS_HTTP = K.HttpRequest ~= nil or K.HAS_HTTPGET

K.TITLE = "Clauded - Universal Aimbot"
K.LOGO_PATH = "Clauded_logo.png"
K.CONFIG_ROOT = "Wrench"
K.CONFIG_DIR = "Wrench/configs"
K.PLACE_DIR = "Wrench/places"
K.AUTOLOAD_FILE = "Wrench/autoload.txt"
K.PLACE_FILE = K.PLACE_DIR .. "/" .. tostring(game.PlaceId) .. ".json"
K.RENDER_NAME = "WrenchRender"
K.LOG = "[Clauded] "

-- Tunables (uncalibrated starting values)
K.MAX_PLAUSIBLE_SPEED = 300 -- studs/s; velocity samples above this are treated as teleports
K.VEL_SMOOTH_ALPHA = 0.35 -- EMA weight of the newest velocity sample
K.MAX_WORLD_COORD = 1e6 -- positions beyond this are rejected as garbage
K.STICKY_FOV_MULT = 1.25 -- a locked target may drift this much past the FOV before dropping
K.MAX_RAY_PASSES = 8 -- how many see-through parts one ray may skip before giving up
K.TP_MAX_RANGE = 5000 -- studs; click teleport ray length
K.MAX_WHITELIST = 200 -- entries kept in the whitelist

K.FULLBRIGHT = {
	Brightness = 2,
	ClockTime = 14,
	GlobalShadows = false,
	Ambient = Color3.fromRGB(178, 178, 178),
	OutdoorAmbient = Color3.fromRGB(178, 178, 178),
}
K.NOFOG = { FogStart = 1e5, FogEnd = 1e5 }

K.CORNERS = { "Top left", "Top right", "Bottom left", "Bottom right" }
K.PRIORITIES = { "Closest to cursor", "Closest in studs", "Lowest health" }
K.PANEL_POSITIONS = { "Under crosshair", "Top left", "Top right", "Bottom left", "Bottom right" }
K.ACCENT_NAMES = { "Rose", "Violet", "Ocean", "Mint", "Ember", "Crimson", "Gold", "Mono" }
K.ACCENT_PRESETS = {
	Rose = Color3.fromRGB(255, 128, 191), Violet = Color3.fromRGB(165, 125, 255),
	Ocean = Color3.fromRGB(80, 170, 255), Mint = Color3.fromRGB(80, 225, 170),
	Ember = Color3.fromRGB(255, 140, 70), Crimson = Color3.fromRGB(255, 80, 95),
	Gold = Color3.fromRGB(255, 205, 60), Mono = Color3.fromRGB(215, 215, 228),
}

-- window surface themes (backgrounds and text). The accent color is separate, so any theme works with any accent.
-- Within one theme the five colors must all differ: the live re-color matches controls by their current color.
K.THEME_NAMES = { "Dark", "Midnight", "Rose", "Slate", "Black" }
K.THEME_KEYS = { "bg", "panel", "row", "text", "dim" }
K.THEMES = {
	Dark = {
		bg = Color3.fromRGB(16, 16, 22), panel = Color3.fromRGB(24, 24, 33), row = Color3.fromRGB(32, 32, 44),
		text = Color3.fromRGB(235, 235, 242), dim = Color3.fromRGB(150, 150, 165),
	},
	Midnight = {
		bg = Color3.fromRGB(8, 11, 22), panel = Color3.fromRGB(14, 19, 36), row = Color3.fromRGB(22, 30, 54),
		text = Color3.fromRGB(228, 234, 250), dim = Color3.fromRGB(125, 138, 172),
	},
	Rose = {
		bg = Color3.fromRGB(24, 14, 20), panel = Color3.fromRGB(36, 22, 31), row = Color3.fromRGB(50, 31, 43),
		text = Color3.fromRGB(250, 236, 243), dim = Color3.fromRGB(176, 140, 160),
	},
	Slate = {
		bg = Color3.fromRGB(24, 26, 30), panel = Color3.fromRGB(33, 36, 42), row = Color3.fromRGB(44, 48, 56),
		text = Color3.fromRGB(236, 238, 242), dim = Color3.fromRGB(150, 156, 168),
	},
	Black = {
		bg = Color3.fromRGB(0, 0, 0), panel = Color3.fromRGB(10, 10, 14), row = Color3.fromRGB(20, 20, 26),
		text = Color3.fromRGB(240, 240, 245), dim = Color3.fromRGB(140, 140, 150),
	},
}

K.R15_BONES = {
	{ "Head", "UpperTorso" }, { "UpperTorso", "LowerTorso" },
	{ "UpperTorso", "LeftUpperArm" }, { "LeftUpperArm", "LeftLowerArm" }, { "LeftLowerArm", "LeftHand" },
	{ "UpperTorso", "RightUpperArm" }, { "RightUpperArm", "RightLowerArm" }, { "RightLowerArm", "RightHand" },
	{ "LowerTorso", "LeftUpperLeg" }, { "LeftUpperLeg", "LeftLowerLeg" }, { "LeftLowerLeg", "LeftFoot" },
	{ "LowerTorso", "RightUpperLeg" }, { "RightUpperLeg", "RightLowerLeg" }, { "RightLowerLeg", "RightFoot" },
}
K.R6_BONES = {
	{ "Head", "Torso" }, { "Torso", "Left Arm" }, { "Torso", "Right Arm" },
	{ "Torso", "Left Leg" }, { "Torso", "Right Leg" },
}
K.MAX_BONES = #K.R15_BONES

K.PART_SETS = {
	Head = { "Head" },
	Torso = { "UpperTorso", "Torso" }, -- first one that exists (R15 then R6)
	Root = { "HumanoidRootPart" },
	Closest = {
		"Head", "UpperTorso", "Torso", "LowerTorso", "HumanoidRootPart",
		"LeftUpperArm", "RightUpperArm", "Left Arm", "Right Arm",
		"LeftUpperLeg", "RightUpperLeg", "Left Leg", "Right Leg",
	},
}

K.BIND_SHORT = {
	MouseButton1 = "M1", MouseButton2 = "M2", MouseButton3 = "M3",
	LeftControl = "LCtrl", RightControl = "RCtrl", LeftShift = "LShift", RightShift = "RShift",
	LeftAlt = "LAlt", RightAlt = "RAlt",
}

---------------------------------------------------------------------------------------------
-- Pure functions (no Roblox game state; checkable outside the game)
---------------------------------------------------------------------------------------------
function K.clamp(v, lo, hi)
	return math.max(lo, math.min(hi, v))
end

function K.roundToStep(v, step, min)
	return min + math.floor((v - min) / step + 0.5) * step
end

function K.isFiniteNumber(n)
	return type(n) == "number" and n == n and n > -math.huge and n < math.huge
end

function K.isPlausibleVec(v)
	return K.isFiniteNumber(v.X) and K.isFiniteNumber(v.Y) and K.isFiniteNumber(v.Z)
		and math.abs(v.X) <= K.MAX_WORLD_COORD and math.abs(v.Y) <= K.MAX_WORLD_COORD
		and math.abs(v.Z) <= K.MAX_WORLD_COORD
end

-- smoothing slider 0..99 -> per-frame blend factor in [0,1], frame-rate independent (60 fps reference)
function K.smoothFactor(smooth, dt)
	local s = K.clamp(smooth, 0, 99) / 100
	return 1 - s ^ (K.clamp(dt, 0, 0.1) * 60)
end

-- exponential moving average of position-derived velocity; teleports are rejected
function K.stepVelocity(prevVel, prevPos, pos, dt, alpha)
	if dt <= 0 then
		return prevVel
	end
	local inst = (pos - prevPos) / dt
	if inst.Magnitude > K.MAX_PLAUSIBLE_SPEED then
		return Vector3.zero
	end
	return prevVel:Lerp(inst, alpha)
end

-- where to aim relative to the target's current position
-- leadTime in seconds; projSpeed 0 = hitscan; gravity only applied for projectiles
function K.predictOffset(vel, studs, leadTime, projSpeed, gravity)
	local t = leadTime
	if projSpeed > 0 then
		t += studs / projSpeed
	end
	local offset = vel * t
	if projSpeed > 0 and gravity > 0 then
		offset += Vector3.new(0, 0.5 * gravity * t * t, 0)
	end
	return offset
end

-- soft aim: assist vector in screen pixels. The assist is a fraction of the user's own movement,
-- aimed at the target, capped by distance-to-target and maxStep.
function K.softAssist(userDelta, toTarget, strengthPct, maxStep, deadzone, minMove, towardOnly)
	local um, d = userDelta.Magnitude, toTarget.Magnitude
	if um < minMove or um <= 0 or d <= deadzone or d <= 0 then
		return Vector2.zero
	end
	if towardOnly and userDelta:Dot(toTarget) <= 0 then
		return Vector2.zero
	end
	local mag = math.min(um * strengthPct / 100, d, maxStep)
	return toTarget.Unit * mag
end

-- aim-part switching. switchMode: "Off" | "Distance" | "Hit chance".
-- Distance: Head when the target is within headWithin studs, otherwise Torso.
-- Hit chance: headRoll (decided once per target by the caller) picks Head, otherwise Torso.
function K.resolvePartMode(base, switchMode, studs, headWithin, headRoll)
	if switchMode == "Distance" then
		return studs <= headWithin and "Head" or "Torso"
	elseif switchMode == "Hit chance" then
		return headRoll and "Head" or "Torso"
	end
	return base
end

-- target priority: true when candidate a beats candidate b. Ties fall back to distance from the cursor.
function K.isBetterTarget(mode, a, b)
	local ka, kb = a.cursorDist, b.cursorDist
	if mode == "Closest in studs" then
		ka, kb = a.studs, b.studs
	elseif mode == "Lowest health" then
		ka, kb = a.health, b.health
	end
	if ka ~= kb then
		return ka < kb
	end
	return a.cursorDist < b.cursorDist
end

-- recoil compensation: pixels to pull down this frame. Waits delaySec after the fire key goes down,
-- then pulls pxPerSec until maxTotal has been pulled in this burst.
function K.recoilStep(heldFor, delaySec, pxPerSec, dt, pulled, maxTotal)
	if heldFor < delaySec or pulled >= maxTotal then
		return 0
	end
	return math.min(pxPerSec * dt, maxTotal - pulled)
end

-- distance fade: 1 right next to you, minAlpha at maxDist
function K.fadeAlpha(studs, maxDist, minAlpha)
	if maxDist <= 0 then
		return 1
	end
	return 1 - (1 - minAlpha) * K.clamp(studs / maxDist, 0, 1)
end

-- off-screen arrow on a ring around the screen centre. dir = screen-space direction to the player.
-- Returns the tip and the two base corners of the triangle.
function K.arrowPoints(center, dir, radius, size)
	local u = dir.Magnitude > 1e-4 and dir.Unit or Vector2.new(0, 1)
	local perp = Vector2.new(-u.Y, u.X)
	local base = center + u * radius
	local back = base - u * (size * 0.4)
	return base + u * size, back + perp * (size * 0.65), back - perp * (size * 0.65)
end

-- radar: world offset (target - you) -> pixel offset from the radar centre. Up on the radar = camera forward.
-- Y-up, right-handed (Roblox). Returns the offset and whether it was pinned to the radar edge.
function K.radarOffset(rel, look, range, half)
	local fwd = Vector3.new(look.X, 0, look.Z)
	fwd = fwd.Magnitude > 1e-3 and fwd.Unit or Vector3.new(0, 0, -1)
	local right = fwd:Cross(Vector3.yAxis)
	local off = Vector2.new(rel:Dot(right), -rel:Dot(fwd)) * (half / math.max(range, 1))
	if off.Magnitude > half then
		return off.Unit * half, true
	end
	return off, false
end

-- top-left pixel of a w*h box tucked into a screen corner
function K.cornerOrigin(corner, viewport, w, h, margin, topInset)
	local left = corner == "Top left" or corner == "Bottom left"
	local top = corner == "Top left" or corner == "Top right"
	local x = left and margin or viewport.X - w - margin
	local y = top and (margin + topInset) or viewport.Y - h - margin
	return Vector2.new(x, y)
end

-- the eight corner-bracket segments of a screen rectangle (x, y = top-left)
function K.cornerSegments(x, y, w, h, len)
	local l = math.min(len, w / 2, h / 2)
	local x2, y2 = x + w, y + h
	return {
		{ Vector2.new(x, y), Vector2.new(x + l, y) },
		{ Vector2.new(x, y), Vector2.new(x, y + l) },
		{ Vector2.new(x2, y), Vector2.new(x2 - l, y) },
		{ Vector2.new(x2, y), Vector2.new(x2, y + l) },
		{ Vector2.new(x, y2), Vector2.new(x + l, y2) },
		{ Vector2.new(x, y2), Vector2.new(x, y2 - l) },
		{ Vector2.new(x2, y2), Vector2.new(x2 - l, y2) },
		{ Vector2.new(x2, y2), Vector2.new(x2, y2 - l) },
	}
end

-- whitelist text <-> table. Format: "userId:name,userId:name". Roblox names are letters, digits and underscore.
function K.parseWhitelist(str)
	local set, n = {}, 0
	for entry in tostring(str or ""):gmatch("[^,]+") do
		local id, name = entry:match("^%s*(%d+):([%w_]*)%s*$")
		id = tonumber(id)
		if id and id > 0 and n < K.MAX_WHITELIST then
			if set[id] == nil then
				n += 1
			end
			set[id] = name
		end
	end
	return set
end

function K.formatWhitelist(set)
	local ids = {}
	for id in pairs(set) do
		table.insert(ids, id)
	end
	table.sort(ids)
	local out = {}
	for _, id in ipairs(ids) do
		table.insert(out, tostring(id) .. ":" .. set[id])
	end
	return table.concat(out, ",")
end

function K.hex(c)
	return string.format("#%02x%02x%02x", math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5))
end

function K.shortBind(name)
	return K.BIND_SHORT[name] or tostring(name)
end

-- wall-check ignore list: "glass, Hitbox ,fence" -> { glass = true, hitbox = true, fence = true }
K.IgnoreNames = {}
function K.parseIgnore(str)
	local set = {}
	for piece in tostring(str or ""):gmatch("[^,]+") do
		local n = piece:match("^%s*(.-)%s*$"):lower()
		if n ~= "" then
			set[n] = true
		end
	end
	K.IgnoreNames = set
end

function K.isBindName(v)
	if v == "None" or v == "MouseButton1" or v == "MouseButton2" or v == "MouseButton3" then
		return true
	end
	local ok, kc = pcall(function()
		return Enum.KeyCode[v]
	end)
	return ok and kc ~= nil
end

function K.toColor3(v)
	if typeof(v) == "Color3" then
		return v
	end
	if type(v) == "table" and #v == 3 and K.isFiniteNumber(v[1]) and K.isFiniteNumber(v[2]) and K.isFiniteNumber(v[3]) then
		return Color3.fromRGB(K.clamp(v[1], 0, 255), K.clamp(v[2], 0, 255), K.clamp(v[3], 0, 255))
	end
	return nil
end

function K.sanitizeName(name)
	local s = tostring(name or ""):gsub("[^%w_%-]", "")
	return (s:sub(1, 32))
end

-- menu search: every word of the query must appear somewhere in the text (case-insensitive, plain match)
function K.matchesQuery(hay, query)
	hay = tostring(hay):lower()
	local any = false
	for word in tostring(query):lower():gmatch("%S+") do
		any = true
		if not hay:find(word, 1, true) then
			return false
		end
	end
	return any
end

---------------------------------------------------------------------------------------------
-- Lifetime / config registry
---------------------------------------------------------------------------------------------
K.Unloaded = false
K.conns = {}
function K.track(c)
	table.insert(K.conns, c)
	return c
end

-- typed as any on purpose: keys are registered at runtime, so the editor's type checker must not
-- infer a fixed key list for this table (that caused "Key 'ui_opacity' not found in table")
local Cfg: any = {}
local Defaults: { [string]: any } = {}
local Setters: { [string]: any } = {}
Cfg.accent = Color3.fromRGB(255, 128, 191) -- must exist before the UI subscribes to accent changes

function K.register(id, default, setter)
	Defaults[id] = default
	Setters[id] = setter
	setter(default)
end

K.accentSubs = {}
function K.onAccent(fn)
	table.insert(K.accentSubs, fn)
	fn()
end
function K.fireAccent()
	for _, fn in ipairs(K.accentSubs) do
		fn()
	end
end

---------------------------------------------------------------------------------------------
-- UI toolkit
---------------------------------------------------------------------------------------------
-- surface colors are filled from the Dark theme here and changed in place by applyTheme
K.C = {
	bg = K.THEMES.Dark.bg,
	panel = K.THEMES.Dark.panel,
	row = K.THEMES.Dark.row,
	text = K.THEMES.Dark.text,
	dim = K.THEMES.Dark.dim,
	logo = Color3.fromRGB(204, 120, 92),
}

function K.new(class, props, children)
	local inst = Instance.new(class)
	local parent
	for k, v in pairs(props or {}) do
		if k == "Parent" then
			parent = v
		else
			inst[k] = v
		end
	end
	for _, child in ipairs(children or {}) do
		child.Parent = inst
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end

local function corner(r)
	return K.new("UICorner", { CornerRadius = UDim.new(0, r) })
end

function K.randomName()
	local s = K.HttpService:GenerateGUID(false):gsub("%-", "")
	return s:sub(1, 12)
end

K.Gui = K.new("ScreenGui", {
	Name = K.randomName(),
	ResetOnSpawn = false,
	IgnoreGuiInset = true,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	DisplayOrder = 999,
})
do
	local parented = false
	if type(gethui) == "function" then
		local ok, h = pcall(gethui)
		if ok and h then
			parented = pcall(function()
				K.Gui.Parent = h
			end)
		end
	end
	if not parented then
		parented = pcall(function()
			K.Gui.Parent = K.CoreGui
		end)
	end
	if not parented then
		K.Gui.Parent = K.LocalPlayer:WaitForChild("PlayerGui")
	end
end

-- toasts
K.Toasts = K.new("Frame", {
	Size = UDim2.fromOffset(300, 220),
	Position = UDim2.new(1, -310, 1, -230),
	BackgroundTransparency = 1,
	Parent = K.Gui,
}, {
	K.new("UIListLayout", {
		Padding = UDim.new(0, 4),
		VerticalAlignment = Enum.VerticalAlignment.Bottom,
		SortOrder = Enum.SortOrder.LayoutOrder,
	}),
})
function K.notify(str)
	local l = K.new("TextLabel", {
		Size = UDim2.new(1, 0, 0, 26),
		BackgroundColor3 = K.C.panel,
		TextColor3 = K.C.text,
		Text = "  " .. str,
		TextXAlignment = Enum.TextXAlignment.Left,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		Parent = K.Toasts,
	}, { corner(5), K.new("UIStroke", { Color = Cfg.accent, Thickness = 1 }) })
	task.delay(3.5, function()
		if l.Parent then
			l:Destroy()
		end
	end)
end

-- status HUD frame (rows are added once every feature exists, see "Status HUD")
K.HUD_W = 200
K.HUD = K.new("Frame", {
	Name = "HUD",
	Size = UDim2.fromOffset(K.HUD_W, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundColor3 = K.C.bg,
	BackgroundTransparency = 0.2,
	BorderSizePixel = 0,
	Parent = K.Gui,
}, {
	corner(6),
	K.new("UIStroke", { Color = K.C.row, Thickness = 1 }),
	K.new("UIPadding", {
		PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6),
		PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8),
	}),
	K.new("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }),
})
K.HudTitle = K.new("TextLabel", {
	Size = UDim2.new(1, 0, 0, 14),
	BackgroundTransparency = 1,
	Text = "CLAUDED",
	Font = Enum.Font.GothamBold,
	TextSize = 11,
	TextXAlignment = Enum.TextXAlignment.Left,
	LayoutOrder = 0,
	Parent = K.HUD,
})
K.onAccent(function()
	K.HudTitle.TextColor3 = Cfg.accent
end)

-- the bottom-right slot sits above the toast stack
K.HUD_PLACE = {
	["Top left"] = { Vector2.new(0, 0), UDim2.fromOffset(10, 46) },
	["Top right"] = { Vector2.new(1, 0), UDim2.new(1, -10, 0, 46) },
	["Bottom left"] = { Vector2.new(0, 1), UDim2.new(0, 10, 1, -10) },
	["Bottom right"] = { Vector2.new(1, 1), UDim2.new(1, -10, 1, -240) },
}
function K.placeHud(where)
	local p = K.HUD_PLACE[where]
	if p then
		K.HUD.AnchorPoint = p[1]
		K.HUD.Position = p[2]
	end
end

-- the target info panel and the FPS readout use the same corner slots, plus one just under the crosshair
K.PANEL_PLACE = {
	["Under crosshair"] = { Vector2.new(0.5, 0), UDim2.new(0.5, 0, 0.5, 70) },
	["Top left"] = K.HUD_PLACE["Top left"],
	["Top right"] = K.HUD_PLACE["Top right"],
	["Bottom left"] = K.HUD_PLACE["Bottom left"],
	["Bottom right"] = K.HUD_PLACE["Bottom right"],
}
function K.placeFrame(frame, where)
	local p = K.PANEL_PLACE[where]
	if p then
		frame.AnchorPoint = p[1]
		frame.Position = p[2]
	end
end

-- target info panel (filled every frame by runTargetInfo)
K.InfoStroke = K.new("UIStroke", { Color = Cfg.accent, Thickness = 1 })
K.InfoPanel = K.new("Frame", {
	Name = "TargetInfo",
	Size = UDim2.fromOffset(190, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundColor3 = K.C.bg,
	BackgroundTransparency = 0.15,
	BorderSizePixel = 0,
	Visible = false,
	Parent = K.Gui,
}, {
	corner(6),
	K.InfoStroke,
	K.new("UIPadding", {
		PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6),
		PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8),
	}),
	K.new("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }),
})
K.InfoName = K.new("TextLabel", {
	Size = UDim2.new(1, 0, 0, 16),
	BackgroundTransparency = 1,
	Text = "",
	Font = Enum.Font.GothamBold,
	TextSize = 13,
	TextColor3 = K.C.text,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextTruncate = Enum.TextTruncate.AtEnd,
	LayoutOrder = 1,
	Parent = K.InfoPanel,
})
K.InfoBarTrack = K.new("Frame", {
	Size = UDim2.new(1, 0, 0, 6),
	BackgroundColor3 = K.C.row,
	BorderSizePixel = 0,
	LayoutOrder = 2,
	Parent = K.InfoPanel,
}, { corner(3) })
K.InfoBarFill = K.new("Frame", {
	Size = UDim2.fromScale(1, 1),
	BorderSizePixel = 0,
	Parent = K.InfoBarTrack,
}, { corner(3) })
K.InfoLine = K.new("TextLabel", {
	Size = UDim2.new(1, 0, 0, 14),
	BackgroundTransparency = 1,
	Text = "",
	Font = Enum.Font.Gotham,
	TextSize = 12,
	TextColor3 = K.C.text,
	TextXAlignment = Enum.TextXAlignment.Left,
	LayoutOrder = 3,
	Parent = K.InfoPanel,
})
K.InfoTool = K.new("TextLabel", {
	Size = UDim2.new(1, 0, 0, 14),
	BackgroundTransparency = 1,
	Text = "",
	Font = Enum.Font.Gotham,
	TextSize = 12,
	TextColor3 = K.C.dim,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextTruncate = Enum.TextTruncate.AtEnd,
	Visible = false,
	LayoutOrder = 4,
	Parent = K.InfoPanel,
})
K.onAccent(function()
	K.InfoStroke.Color = Cfg.accent
end)

-- FPS / ping readout
K.PerfFrame = K.new("Frame", {
	Name = "Perf",
	Size = UDim2.fromOffset(0, 0),
	AutomaticSize = Enum.AutomaticSize.XY,
	BackgroundColor3 = K.C.bg,
	BackgroundTransparency = 0.2,
	BorderSizePixel = 0,
	Visible = false,
	Parent = K.Gui,
}, {
	corner(6),
	K.new("UIStroke", { Color = K.C.row, Thickness = 1 }),
	K.new("UIPadding", {
		PaddingTop = UDim.new(0, 4), PaddingBottom = UDim.new(0, 4),
		PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8),
	}),
})
K.PerfLabel = K.new("TextLabel", {
	Size = UDim2.fromOffset(0, 16),
	AutomaticSize = Enum.AutomaticSize.X,
	BackgroundTransparency = 1,
	Text = "FPS --",
	Font = Enum.Font.GothamMedium,
	TextSize = 12,
	TextColor3 = K.C.text,
	Parent = K.PerfFrame,
})

-- window. Root only carries the position, so dragging is unaffected by the menu scale (UIScale lives on Main)
K.WIN_W, K.WIN_H = 660, 480
K.Root = K.new("Frame", {
	Name = "Root",
	Size = UDim2.new(),
	Position = UDim2.new(0.5, -K.WIN_W / 2, 0.5, -K.WIN_H / 2),
	BackgroundTransparency = 1,
	Parent = K.Gui,
})
K.Main = K.new("Frame", {
	Name = "Main",
	Size = UDim2.fromOffset(K.WIN_W, K.WIN_H),
	BackgroundColor3 = K.C.bg,
	BorderSizePixel = 0,
	Parent = K.Root,
}, { corner(8), K.new("UIStroke", { Color = K.C.row, Thickness = 1 }) })
K.MainScale = K.new("UIScale", { Scale = 1, Parent = K.Main })

-- dropdown popup: a scrollable list that opens under the clicked box. Lives inside Main so it follows
-- the window's position and scale. A transparent full-window button behind it closes it on any outside click.
K.POPUP_ROW = 24
K.POPUP_MAX_ROWS = 7
K.OpenPopup = nil

function K.closePopup()
	if K.OpenPopup then
		local p = K.OpenPopup
		K.OpenPopup = nil
		pcall(function()
			p.overlay:Destroy()
		end)
		pcall(function()
			p.list:Destroy()
		end)
	end
end

-- builds the overlay + scrolling list shared by dropdowns and search results; returns the list
function K.buildPopup(x, y, w, listH)
	K.closePopup()
	local overlay = K.new("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		AutoButtonColor = false,
		Text = "",
		ZIndex = 49,
		Parent = K.Main,
	})
	local list = K.new("ScrollingFrame", {
		Size = UDim2.fromOffset(w, listH),
		Position = UDim2.fromOffset(x, y),
		BackgroundColor3 = K.C.panel,
		BorderSizePixel = 0,
		ScrollBarThickness = 3,
		ScrollBarImageColor3 = Cfg.accent,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(),
		ZIndex = 50,
		Parent = K.Main,
	}, {
		corner(5),
		K.new("UIStroke", { Color = Cfg.accent, Thickness = 1 }),
		K.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }),
		K.new("UIPadding", {
			PaddingTop = UDim.new(0, 3), PaddingBottom = UDim.new(0, 3),
			PaddingLeft = UDim.new(0, 3), PaddingRight = UDim.new(0, 6),
		}),
	})
	K.OpenPopup = { overlay = overlay, list = list }
	overlay.Activated:Connect(K.closePopup)
	return list
end

function K.openDropdown(anchor, obj)
	K.closePopup()
	local opts = obj.options
	if #opts == 0 then
		return
	end
	local scale = math.max(K.MainScale.Scale, 0.01)
	local rel = (anchor.AbsolutePosition - K.Main.AbsolutePosition) / scale
	local w = anchor.AbsoluteSize.X / scale
	local h = anchor.AbsoluteSize.Y / scale
	local listH = math.min(#opts, K.POPUP_MAX_ROWS) * K.POPUP_ROW + 6
	local y = rel.Y + h + 2
	if y + listH > K.WIN_H - 4 then
		y = math.max(rel.Y - listH - 2, 4)
	end
	local list = K.buildPopup(rel.X, y, w, listH)
	for i, opt in ipairs(opts) do
		local selected = (opt == obj.value)
		local item = K.new("TextButton", {
			Size = UDim2.new(1, 0, 0, K.POPUP_ROW),
			BackgroundColor3 = K.C.row,
			BackgroundTransparency = 1,
			AutoButtonColor = false,
			Text = tostring(opt),
			Font = selected and Enum.Font.GothamBold or Enum.Font.Gotham,
			TextSize = 12,
			TextColor3 = selected and Cfg.accent or K.C.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			LayoutOrder = i,
			Parent = list,
		}, { corner(4), K.new("UIPadding", { PaddingLeft = UDim.new(0, 8) }) })
		item.MouseEnter:Connect(function()
			item.BackgroundTransparency = 0
		end)
		item.MouseLeave:Connect(function()
			item.BackgroundTransparency = 1
		end)
		item.Activated:Connect(function()
			K.closePopup()
			obj:set(opt)
		end)
	end
end

-- menu scale: grows and shrinks around the window centre so it does not jump
function K.applyScale(s)
	local old = K.MainScale.Scale
	if s == old then
		return
	end
	local shift = (s - old) / 2
	local p = K.Root.Position
	K.Root.Position = UDim2.new(p.X.Scale, p.X.Offset - K.WIN_W * shift, p.Y.Scale, p.Y.Offset - K.WIN_H * shift)
	K.MainScale.Scale = s
end

-- menu opacity: fades the window backgrounds only, so text stays readable
K.SurfaceBase = setmetatable({}, { __mode = "k" })
function K.fadeSurface(inst, opacity)
	local base = K.SurfaceBase[inst]
	if base == nil then
		base = inst.BackgroundTransparency
		K.SurfaceBase[inst] = base
	end
	if base < 1 then
		inst.BackgroundTransparency = 1 - (1 - base) * opacity
	end
end
function K.applyOpacity()
	local opacity = (Cfg.ui_opacity or 100) / 100
	K.fadeSurface(K.Main, opacity)
	for _, d in ipairs(K.Main:GetDescendants()) do
		if d:IsA("GuiObject") then
			K.fadeSurface(d, opacity)
		end
	end
end

-- window theme: changes the shared surface colors in place, then re-colors every control that still carries
-- an old surface color (backgrounds, text, placeholders, strokes), across the menu, HUD and panels.
-- Controls whose color the user picked, and accent-colored ones, never match an old surface color, so they stay.
function K.applyTheme(name)
	local t = K.THEMES[name]
	if not t then
		return
	end
	local old = table.clone(K.C)
	for _, k in ipairs(K.THEME_KEYS) do
		K.C[k] = t[k]
	end
	local changes = {}
	for _, k in ipairs(K.THEME_KEYS) do
		if old[k] ~= K.C[k] then
			table.insert(changes, { old[k], K.C[k] })
		end
	end
	if #changes == 0 then
		return
	end
	local function swap(cur)
		for _, m in ipairs(changes) do
			if cur == m[1] then
				return m[2]
			end
		end
		return nil
	end
	for _, d in ipairs(K.Gui:GetDescendants()) do
		if d:IsA("GuiObject") then
			local n = swap(d.BackgroundColor3)
			if n then
				d.BackgroundColor3 = n
			end
			if d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox") then
				n = swap(d.TextColor3)
				if n then
					d.TextColor3 = n
				end
			end
			if d:IsA("TextBox") then
				n = swap(d.PlaceholderColor3)
				if n then
					d.PlaceholderColor3 = n
				end
			end
		elseif d:IsA("UIStroke") then
			local n = swap(d.Color)
			if n then
				d.Color = n
			end
		end
	end
	K.closePopup()
	K.fireAccent() -- toggles, tabs and sliders redraw themselves from the new colors
end

K.TitleBar = K.new("Frame", {
	Size = UDim2.new(1, 0, 0, 34),
	BackgroundColor3 = K.C.panel,
	BorderSizePixel = 0,
	Parent = K.Main,
}, { corner(8) })

-- logo: the PNG from the executor workspace if present, otherwise a drawn twelve-ray starburst
function K.buildLogo(parent)
	local holder = K.new("Frame", {
		Size = UDim2.fromOffset(22, 22),
		Position = UDim2.fromOffset(9, 6),
		BackgroundTransparency = 1,
		Parent = parent,
	})
	local asset
	if type(getcustomasset) == "function" and type(isfile) == "function" then
		local ok, id = pcall(function()
			if isfile(K.LOGO_PATH) then
				return getcustomasset(K.LOGO_PATH)
			end
		end)
		if ok and id then
			asset = id
		end
	end
	if asset then
		K.new("ImageLabel", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Image = asset,
			ScaleType = Enum.ScaleType.Fit,
			Parent = holder,
		})
		return
	end
	for i = 0, 5 do
		K.new("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromOffset(3, 22),
			Rotation = i * 30,
			BackgroundColor3 = K.C.logo,
			BorderSizePixel = 0,
			Parent = holder,
		}, { corner(1) })
	end
end
K.buildLogo(K.TitleBar)

K.new("TextLabel", {
	Size = UDim2.new(1, -80, 1, 0),
	Position = UDim2.fromOffset(38, 0),
	BackgroundTransparency = 1,
	Text = K.TITLE,
	Font = Enum.Font.GothamBold,
	TextSize = 14,
	TextColor3 = K.C.text,
	TextXAlignment = Enum.TextXAlignment.Left,
	Parent = K.TitleBar,
})

-- close button: hides the menu (the menu key brings it back)
K.CloseBtn = K.new("TextButton", {
	Size = UDim2.fromOffset(24, 22),
	Position = UDim2.new(1, -30, 0, 6),
	BackgroundColor3 = K.C.row,
	BackgroundTransparency = 1,
	AutoButtonColor = false,
	Text = "x",
	Font = Enum.Font.GothamBold,
	TextSize = 13,
	TextColor3 = K.C.dim,
	Parent = K.TitleBar,
}, { corner(5) })
K.CloseBtn.MouseEnter:Connect(function()
	K.CloseBtn.BackgroundTransparency = 0
	K.CloseBtn.TextColor3 = K.C.text
end)
K.CloseBtn.MouseLeave:Connect(function()
	K.CloseBtn.BackgroundTransparency = 1
	K.CloseBtn.TextColor3 = K.C.dim
end)
K.CloseBtn.Activated:Connect(function()
	if Cfg.menu_key == "None" then
		return K.notify("set a menu toggle key in Settings first, or you cannot reopen the menu")
	end
	K.closePopup()
	K.Main.Visible = false
	K.notify("menu hidden - press " .. tostring(Cfg.menu_key) .. " to show it again")
end)

K.AccentLine = K.new("Frame", {
	Size = UDim2.new(1, 0, 0, 2),
	Position = UDim2.fromOffset(0, 34),
	BorderSizePixel = 0,
	Parent = K.Main,
})
K.onAccent(function()
	K.AccentLine.BackgroundColor3 = Cfg.accent
end)

K.Drag = nil -- active drag callback (window move or slider)
K.TitleBar.InputBegan:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
		local startMouse, startPos = input.Position, K.Root.Position
		K.Drag = function(inp)
			local d = inp.Position - startMouse
			K.Root.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end
end)
K.track(K.UIS.InputChanged:Connect(function(input)
	if K.Drag and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
		K.Drag(input)
	end
end))
K.track(K.UIS.InputEnded:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
		K.Drag = nil
	end
end))

K.TabBar = K.new("Frame", {
	Size = UDim2.new(0, 130, 1, -84),
	Position = UDim2.fromOffset(6, 76),
	BackgroundTransparency = 1,
	Parent = K.Main,
}, { K.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }) })
K.PageHost = K.new("Frame", {
	Size = UDim2.new(1, -146, 1, -50),
	Position = UDim2.fromOffset(140, 44),
	BackgroundTransparency = 1,
	Parent = K.Main,
})

K.Page = {}
K.Page.__index = K.Page
K.Tabs = {}
K.SelectedTab = nil

function K.renderTabs()
	for _, t in ipairs(K.Tabs) do
		local on = (t == K.SelectedTab)
		t.scroll.Visible = on
		t.ind.Visible = on
		t.ind.BackgroundColor3 = Cfg.accent
		t.btn.TextColor3 = on and Cfg.accent or K.C.dim
		t.btn.BackgroundColor3 = on and K.C.row or K.C.bg
	end
end
K.onAccent(K.renderTabs)

function K.addTab(name)
	local btn = K.new("TextButton", {
		Size = UDim2.new(1, 0, 0, 30),
		BackgroundColor3 = K.C.bg,
		AutoButtonColor = false,
		Text = name,
		Font = Enum.Font.GothamMedium,
		TextSize = 13,
		TextColor3 = K.C.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		LayoutOrder = #K.Tabs + 1,
		Parent = K.TabBar,
	}, { corner(5), K.new("UIPadding", { PaddingLeft = UDim.new(0, 14) }) })
	local ind = K.new("Frame", {
		Size = UDim2.fromOffset(3, 16),
		Position = UDim2.new(0, -10, 0.5, -8),
		BorderSizePixel = 0,
		Visible = false,
		Parent = btn,
	}, { corner(2) })
	local scroll = K.new("ScrollingFrame", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 3,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(),
		Visible = false,
		Parent = K.PageHost,
	}, {
		K.new("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }),
		K.new("UIPadding", { PaddingRight = UDim.new(0, 8) }),
	})
	K.onAccent(function()
		scroll.ScrollBarImageColor3 = Cfg.accent
	end)
	local tab = { btn = btn, scroll = scroll, ind = ind, name = name }
	table.insert(K.Tabs, tab)
	btn.MouseEnter:Connect(function()
		if K.SelectedTab ~= tab then
			btn.BackgroundColor3 = K.C.panel
		end
	end)
	btn.MouseLeave:Connect(function()
		if K.SelectedTab ~= tab then
			btn.BackgroundColor3 = K.C.bg
		end
	end)
	btn.Activated:Connect(function()
		K.closePopup()
		K.SelectedTab = tab
		K.renderTabs()
	end)
	if not K.SelectedTab then
		K.SelectedTab = tab
	end
	return setmetatable({ Scroll = scroll, n = 0, tab = tab }, K.Page)
end

function K.nextOrder(page)
	page.n += 1
	return page.n
end

-- every control row is recorded here so the search box can find it and jump to it
K.SearchIndex = {}
function K.indexRow(page, frame, str)
	local sec = page.cur
	table.insert(K.SearchIndex, {
		tab = page.tab, sec = sec, frame = frame, text = str, secName = sec and sec.name or "",
	})
end

function K.row(page, h)
	local f = K.new("Frame", {
		Size = UDim2.new(1, 0, 0, h),
		BackgroundColor3 = K.C.row,
		BorderSizePixel = 0,
		LayoutOrder = K.nextOrder(page),
		Parent = page.Scroll,
	}, { corner(5) })
	local sec = page.cur
	if sec then
		table.insert(sec.rows, f)
		f.Visible = not sec.collapsed
	end
	return f
end

function K.label(parent, str)
	return K.new("TextLabel", {
		Size = UDim2.new(1, -170, 1, 0),
		Position = UDim2.fromOffset(10, 0),
		BackgroundTransparency = 1,
		Text = str,
		Font = Enum.Font.Gotham,
		TextSize = 13,
		TextColor3 = K.C.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = parent,
	})
end

-- generic slider body: fills frame f; the caller registers the config value and calls render()
function K.buildSlider(f, str, min, max, step, getV, setV, suffix)
	K.new("TextLabel", {
		Size = UDim2.new(1, -110, 0, 22),
		Position = UDim2.fromOffset(10, 2),
		BackgroundTransparency = 1,
		Text = str,
		Font = Enum.Font.Gotham,
		TextSize = 13,
		TextColor3 = K.C.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = f,
	})
	local val = K.new("TextLabel", {
		Size = UDim2.fromOffset(100, 22),
		Position = UDim2.new(1, -110, 0, 2),
		BackgroundTransparency = 1,
		Text = "",
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextColor3 = K.C.dim,
		TextXAlignment = Enum.TextXAlignment.Right,
		Parent = f,
	})
	local track_ = K.new("Frame", {
		Size = UDim2.new(1, -20, 0, 6),
		Position = UDim2.fromOffset(10, 29),
		BackgroundColor3 = K.C.bg,
		BorderSizePixel = 0,
		Parent = f,
	}, { corner(3) })
	local fill = K.new("Frame", {
		Size = UDim2.fromScale(0, 1),
		BorderSizePixel = 0,
		Parent = track_,
	}, { corner(3) })
	K.onAccent(function()
		fill.BackgroundColor3 = Cfg.accent
	end)
	local hit = K.new("TextButton", {
		Size = UDim2.new(1, -20, 0, 18),
		Position = UDim2.fromOffset(10, 23),
		BackgroundTransparency = 1,
		Text = "",
		Parent = f,
	})
	local dec = step >= 1 and 0 or (step >= 0.1 and 1 or 2)
	local function render()
		local v = getV()
		fill.Size = UDim2.new(K.clamp((v - min) / (max - min), 0, 1), 0, 1, 0)
		val.Text = string.format("%." .. dec .. "f", v) .. (suffix or "")
	end
	local function fromInput(x)
		local a = K.clamp((x - hit.AbsolutePosition.X) / math.max(hit.AbsoluteSize.X, 1), 0, 1)
		setV(K.roundToStep(min + a * (max - min), step, min))
	end
	hit.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			fromInput(input.Position.X)
			K.Drag = function(inp)
				fromInput(inp.Position.X)
			end
		end
	end)
	return render
end

-- collapsible section header: click to fold or unfold every row below it, up to the next header
function K.Page:section(str, collapsed)
	local sec = { rows = {}, collapsed = collapsed == true, name = str, render = function() end }
	self.cur = sec
	local hdr = K.new("TextButton", {
		Size = UDim2.new(1, 0, 0, 26),
		BackgroundTransparency = 1,
		AutoButtonColor = false,
		Text = "",
		Font = Enum.Font.GothamBold,
		TextSize = 11,
		TextXAlignment = Enum.TextXAlignment.Left,
		LayoutOrder = K.nextOrder(self),
		Parent = self.Scroll,
	}, { K.new("UIPadding", { PaddingLeft = UDim.new(0, 2), PaddingTop = UDim.new(0, 6) }) })
	local function render()
		hdr.Text = (sec.collapsed and "[+]  " or "[-]  ") .. string.upper(str)
		for _, r in ipairs(sec.rows) do
			r.Visible = not sec.collapsed
		end
	end
	hdr.Activated:Connect(function()
		sec.collapsed = not sec.collapsed
		render()
	end)
	K.onAccent(function()
		hdr.TextColor3 = Cfg.accent
	end)
	sec.render = render
	render()
end

-- returns the text label so callers can update it
function K.Page:note(str, h)
	local r = K.row(self, h or 30)
	return K.new("TextLabel", {
		Size = UDim2.new(1, -20, 1, 0),
		Position = UDim2.fromOffset(10, 0),
		BackgroundTransparency = 1,
		Text = str,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextColor3 = K.C.dim,
		TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = r,
	})
end

function K.Page:toggle(id, str, default, onChange)
	local r = K.row(self, 30)
	K.label(r, str)
	K.indexRow(self, r, str)
	local sw = K.new("Frame", {
		Size = UDim2.fromOffset(34, 16),
		Position = UDim2.new(1, -44, 0.5, -8),
		BackgroundColor3 = K.C.bg,
		BorderSizePixel = 0,
		Parent = r,
	}, { corner(8) })
	local knob = K.new("Frame", {
		Size = UDim2.fromOffset(12, 12),
		Position = UDim2.fromOffset(2, 2),
		BackgroundColor3 = K.C.text,
		BorderSizePixel = 0,
		Parent = sw,
	}, { corner(6) })
	local btn = K.new("TextButton", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "", Parent = r })
	local function render()
		local on = Cfg[id] == true
		sw.BackgroundColor3 = on and Cfg.accent or K.C.bg
		knob.Position = on and UDim2.fromOffset(20, 2) or UDim2.fromOffset(2, 2)
	end
	K.register(id, default, function(v)
		if type(v) ~= "boolean" then
			return false
		end
		Cfg[id] = v
		render()
		if onChange then
			onChange(v)
		end
		return true
	end)
	K.onAccent(render)
	btn.Activated:Connect(function()
		Setters[id](not Cfg[id])
	end)
end

function K.Page:slider(id, str, min, max, default, step, suffix, onChange)
	local r = K.row(self, 40)
	K.indexRow(self, r, str)
	local render
	render = K.buildSlider(r, str, min, max, step, function()
		return Cfg[id]
	end, function(v)
		Setters[id](v)
	end, suffix)
	K.register(id, default, function(v)
		if not K.isFiniteNumber(v) then
			return false
		end
		Cfg[id] = K.clamp(v, min, max)
		render()
		if onChange then
			onChange(Cfg[id])
		end
		return true
	end)
end

-- click the box to open a list under it, click an option to pick it, click anywhere else to close
function K.Page:dropdown(id, str, options, default, onChange)
	local r = K.row(self, 30)
	K.label(r, str)
	K.indexRow(self, r, str)
	local btn = K.new("TextButton", {
		Size = UDim2.fromOffset(140, 20),
		Position = UDim2.new(1, -150, 0.5, -10),
		BackgroundColor3 = K.C.bg,
		AutoButtonColor = false,
		Text = "",
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextColor3 = K.C.text,
		Parent = r,
	}, { corner(4) })
	local obj = { options = options, value = default }
	local function render()
		btn.Text = tostring(obj.value or "select") .. "  v"
	end
	function obj:set(v)
		for _, o in ipairs(self.options) do
			if o == v then
				self.value = v
				if id then
					Cfg[id] = v
				end
				render()
				if onChange then
					onChange(v)
				end
				return true
			end
		end
		return false
	end
	function obj:setOptions(list, keep)
		self.options = list
		if not (keep and table.find(list, self.value)) then
			self.value = list[1]
		end
		render()
	end
	btn.Activated:Connect(function()
		K.openDropdown(btn, obj)
	end)
	if id then
		K.register(id, default, function(v)
			return obj:set(v)
		end)
	else
		render()
	end
	return obj
end

K.Listening = nil
function K.Page:bind(id, str, default)
	local r = K.row(self, 30)
	K.label(r, str)
	K.indexRow(self, r, str)
	local btn = K.new("TextButton", {
		Size = UDim2.fromOffset(140, 20),
		Position = UDim2.new(1, -150, 0.5, -10),
		BackgroundColor3 = K.C.bg,
		Text = "",
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextColor3 = K.C.text,
		Parent = r,
	}, { corner(4) })
	K.register(id, default, function(v)
		if type(v) ~= "string" or not K.isBindName(v) then
			return false
		end
		Cfg[id] = v
		btn.Text = v
		return true
	end)
	btn.Activated:Connect(function()
		K.Listening = { id = id }
		btn.Text = "press a key... (Esc = none)"
	end)
end

function K.Page:color(id, str, default, onChange)
	local r = K.row(self, 30)
	r.ClipsDescendants = true
	K.label(r, str)
	K.indexRow(self, r, str)
	local swatch = K.new("TextButton", {
		Size = UDim2.fromOffset(40, 18),
		Position = UDim2.new(1, -50, 0, 6),
		Text = "",
		BorderSizePixel = 0,
		Parent = r,
	}, { corner(4), K.new("UIStroke", { Color = K.C.text, Thickness = 1, Transparency = 0.6 }) })
	local body = K.new("Frame", {
		Size = UDim2.new(1, 0, 0, 120),
		Position = UDim2.fromOffset(0, 32),
		BackgroundTransparency = 1,
		Parent = r,
	}, { K.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }) })
	local hsv = { 0, 0, 1 }
	local function applyColor(c)
		Cfg[id] = c
		swatch.BackgroundColor3 = c
		if onChange then
			onChange(c)
		end
	end
	local renders = {}
	local function sub(i, str2, max, scale)
		local f = K.new("Frame", { Size = UDim2.new(1, 0, 0, 40), BackgroundTransparency = 1, LayoutOrder = i, Parent = body })
		renders[i] = K.buildSlider(f, str2, 0, max, 1, function()
			return hsv[i] * max / scale
		end, function(v)
			hsv[i] = K.clamp(v * scale / max, 0, 1)
			applyColor(Color3.fromHSV(hsv[1], hsv[2], hsv[3]))
			renders[i]()
		end, "")
	end
	sub(1, "Hue", 360, 1)
	sub(2, "Saturation", 100, 1)
	sub(3, "Brightness", 100, 1)
	K.register(id, default, function(v)
		local c = K.toColor3(v)
		if not c then
			return false
		end
		hsv[1], hsv[2], hsv[3] = c:ToHSV()
		applyColor(c)
		for i = 1, 3 do
			renders[i]()
		end
		return true
	end)
	local open = false
	swatch.Activated:Connect(function()
		open = not open
		r.Size = UDim2.new(1, 0, 0, open and 154 or 30)
	end)
end

function K.Page:button(str, fn)
	local r = K.row(self, 30)
	K.indexRow(self, r, str)
	local b = K.new("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = str,
		Font = Enum.Font.GothamMedium,
		TextSize = 13,
		Parent = r,
	})
	K.onAccent(function()
		b.TextColor3 = Cfg.accent
	end)
	b.Activated:Connect(function()
		local ok, err = pcall(fn)
		if not ok then
			K.notify("error: " .. tostring(err))
		end
	end)
end

-- text box row. With an id it is a config value (id, default, optional onChange); without, a plain box.
function K.Page:input(str, placeholder, id, default, onChange)
	local r = K.row(self, 30)
	K.label(r, str)
	K.indexRow(self, r, str)
	local box = K.new("TextBox", {
		Size = UDim2.fromOffset(140, 20),
		Position = UDim2.new(1, -150, 0.5, -10),
		BackgroundColor3 = K.C.bg,
		TextColor3 = K.C.text,
		PlaceholderText = placeholder or "",
		PlaceholderColor3 = K.C.dim,
		Text = "",
		ClearTextOnFocus = false,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		Parent = r,
	}, { corner(4) })
	if id then
		K.register(id, default or "", function(v)
			if type(v) ~= "string" then
				return false
			end
			v = v:sub(1, 200)
			Cfg[id] = v
			box.Text = v
			if onChange then
				onChange(v)
			end
			return true
		end)
		box.FocusLost:Connect(function()
			Setters[id](box.Text)
		end)
	end
	return box
end

---------------------------------------------------------------------------------------------
-- Search (menu)
---------------------------------------------------------------------------------------------
K.SEARCH_MAX = 30
K.SearchBox = K.new("TextBox", {
	Name = "Search",
	Size = UDim2.fromOffset(130, 26),
	Position = UDim2.fromOffset(6, 42),
	BackgroundColor3 = K.C.panel,
	TextColor3 = K.C.text,
	PlaceholderText = "Search settings...",
	PlaceholderColor3 = K.C.dim,
	Text = "",
	ClearTextOnFocus = false,
	Font = Enum.Font.Gotham,
	TextSize = 12,
	TextXAlignment = Enum.TextXAlignment.Left,
	ZIndex = 51,
	Parent = K.Main,
}, { corner(5), K.new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }) })
K.lastFound = {}

-- "Tab / Section" (just "Tab" when the section has the same name), so repeated labels can be told apart
function K.whereLabel(e)
	if e.secName ~= "" and e.secName:lower() ~= e.tab.name:lower() then
		return e.tab.name .. " / " .. e.secName
	end
	return e.tab.name
end

function K.escapeRich(s)
	return (tostring(s):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

-- opens the entry's tab, unfolds its section, scrolls to the row and flashes it
function K.jumpTo(entry)
	K.closePopup()
	local tab = entry.tab
	K.SelectedTab = tab
	if entry.sec and entry.sec.collapsed then
		entry.sec.collapsed = false
		entry.sec.render()
	end
	K.renderTabs()
	task.delay(0.06, function()
		if K.Unloaded then
			return
		end
		local f = entry.frame
		if not f.Parent then
			return
		end
		local sc = tab.scroll
		local scale = math.max(K.MainScale.Scale, 0.01)
		local y = (f.AbsolutePosition.Y - sc.AbsolutePosition.Y) / scale + sc.CanvasPosition.Y - 6
		sc.CanvasPosition = Vector2.new(0, math.max(y, 0))
		f.BackgroundColor3 = K.C.row:Lerp(Cfg.accent, 0.4)
		task.delay(0.7, function()
			if f.Parent then
				f.BackgroundColor3 = K.C.row
			end
		end)
	end)
end

function K.showSearchResults()
	local query = K.SearchBox.Text
	if query:match("^%s*$") then
		K.lastFound = {}
		return K.closePopup()
	end
	local found = {}
	for _, e in ipairs(K.SearchIndex) do
		if K.matchesQuery(e.text .. " " .. e.secName, query) then
			table.insert(found, e)
			if #found >= K.SEARCH_MAX then
				break
			end
		end
	end
	K.lastFound = found
	local rows = math.max(#found, 1)
	local list = K.buildPopup(6, 72, 300, math.min(rows, K.POPUP_MAX_ROWS) * K.POPUP_ROW + 6)
	if #found == 0 then
		K.new("TextLabel", {
			Size = UDim2.new(1, 0, 0, K.POPUP_ROW),
			BackgroundTransparency = 1,
			Text = "No matching settings",
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextColor3 = K.C.dim,
			TextXAlignment = Enum.TextXAlignment.Left,
			Parent = list,
		}, { K.new("UIPadding", { PaddingLeft = UDim.new(0, 8) }) })
		return
	end
	local dim = K.hex(K.C.dim)
	for i, e in ipairs(found) do
		local item = K.new("TextButton", {
			Size = UDim2.new(1, 0, 0, K.POPUP_ROW),
			BackgroundColor3 = K.C.row,
			BackgroundTransparency = 1,
			AutoButtonColor = false,
			RichText = true,
			Text = ('<b>%s</b>   <font color="%s">%s</font>'):format(K.escapeRich(e.text), dim, K.escapeRich(K.whereLabel(e))),
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextColor3 = K.C.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			LayoutOrder = i,
			Parent = list,
		}, { corner(4), K.new("UIPadding", { PaddingLeft = UDim.new(0, 8) }) })
		item.MouseEnter:Connect(function()
			item.BackgroundTransparency = 0
		end)
		item.MouseLeave:Connect(function()
			item.BackgroundTransparency = 1
		end)
		item.Activated:Connect(function()
			K.SearchBox.Text = ""
			K.jumpTo(e)
		end)
	end
end

K.SearchBox:GetPropertyChangedSignal("Text"):Connect(K.showSearchResults)
K.SearchBox.Focused:Connect(function()
	if not K.SearchBox.Text:match("^%s*$") then
		K.showSearchResults()
	end
end)
K.SearchBox.FocusLost:Connect(function(enterPressed)
	local first = K.lastFound[1]
	if enterPressed and first then
		K.SearchBox.Text = ""
		K.jumpTo(first)
	end
end)

---------------------------------------------------------------------------------------------
-- Input helpers
---------------------------------------------------------------------------------------------
function K.isBindDown(v)
	if v == "None" or K.UIS:GetFocusedTextBox() then
		return false
	end
	if v:sub(1, 5) == "Mouse" then
		return K.UIS:IsMouseButtonPressed(Enum.UserInputType[v])
	end
	return K.UIS:IsKeyDown(Enum.KeyCode[v])
end

function K.bindActive(mode, bind)
	if mode == "Always" then
		return true
	end
	return K.isBindDown(bind)
end

---------------------------------------------------------------------------------------------
-- Tabs and options (defaults live here, one place)
---------------------------------------------------------------------------------------------
K.TabAim = K.addTab("Aimbot")
K.TabSoft = K.addTab("Soft Aim")
K.TabTrig = K.addTab("Triggerbot")
K.TabTgt = K.addTab("Targeting")
K.TabVis = K.addTab("ESP")
K.TabCham = K.addTab("Chams")
K.TabOver = K.addTab("Overlay")
K.TabPlayers = K.addTab("Players")
K.TabMisc = K.addTab("Misc")
K.TabSet = K.addTab("Settings")

-- Aimbot
K.TabAim:section("Aimbot")
K.TabAim:toggle("aim_enabled", "Enabled", false)
K.TabAim:bind("hk_aim", "Toggle hotkey", "None")
K.TabAim:bind("aim_key", "Aim key", "MouseButton2")
K.TabAim:dropdown("aim_mode", "Activation", { "Hold", "Always" }, "Hold")
K.TabAim:dropdown("aim_method", "Method", { "Camera", "Mouse" }, "Camera")
K.TabAim:slider("aim_smooth", "Smoothing (0 = instant)", 0, 99, 40, 1, "")
K.TabAim:toggle("aim_sticky", "Sticky target while key held", true)
K.TabAim:slider("aim_mousescale", "Mouse method gain (uncalibrated)", 0.1, 5, 1, 0.05, "x")
K.TabAim:section("Target")
K.TabAim:dropdown("aim_priority", "Target priority", K.PRIORITIES, "Closest to cursor")
K.TabAim:note("Only targets inside the FOV circle are considered. Priority decides which of them is locked.", 30)
K.TabAim:section("Aim part")
K.TabAim:dropdown("aim_part", "Aim part", { "Head", "Torso", "Root", "Closest" }, "Head")
K.TabAim:dropdown("aim_partswitch", "Part switching", { "Off", "Distance", "Hit chance" }, "Off")
K.TabAim:note("Part switching overrides Aim part while on: Distance = Head within the range below, else Torso. Hit chance = rolled once per target, Head or Torso.", 44)
K.TabAim:slider("aim_headdist", "Head when within (Distance)", 5, 500, 60, 5, " studs")
K.TabAim:slider("aim_headchance", "Head chance (Hit chance)", 0, 100, 50, 1, "%")
K.TabAim:section("FOV")
K.TabAim:slider("aim_fov", "FOV radius", 10, 800, 120, 1, " px")
K.TabAim:toggle("aim_showfov", "Show FOV circle", true)
K.TabAim:color("aim_fovcolor", "FOV circle color", Color3.fromRGB(255, 255, 255))
K.TabAim:section("Recoil compensation")
K.TabAim:note(K.HAS_MOUSEMOVE and "mousemoverel detected." or "mousemoverel NOT detected on this executor: recoil compensation is disabled.", 30)
K.TabAim:toggle("rc_enabled", "Enabled", false)
K.TabAim:bind("hk_rc", "Toggle hotkey", "None")
K.TabAim:bind("rc_key", "Fire key (while held)", "MouseButton1")
K.TabAim:slider("rc_delay", "Start delay after fire", 0, 500, 40, 5, " ms")
K.TabAim:slider("rc_strength", "Pull-down speed (uncalibrated)", 0, 600, 120, 5, " px/s")
K.TabAim:slider("rc_max", "Max pull per burst (uncalibrated)", 0, 600, 150, 5, " px")
K.TabAim:note("All three values are starting points: the right pull depends on the weapon and your sensitivity, so tune them per game. Works best with the aimbot off or on the Camera method.", 56)

-- Soft aim
K.TabSoft:section("Soft aim")
K.TabSoft:note("Assists only while you are moving the mouse. The nudge is a fraction of your own movement, pointed at the nearest target in the soft FOV.", 44)
K.TabSoft:toggle("soft_enabled", "Enabled", false)
K.TabSoft:bind("hk_soft", "Toggle hotkey", "None")
K.TabSoft:dropdown("soft_mode", "Activation", { "Always", "Hold" }, "Always")
K.TabSoft:bind("soft_key", "Hold key", "MouseButton1")
K.TabSoft:dropdown("soft_part", "Aim part", { "Head", "Torso", "Root", "Closest" }, "Closest")
K.TabSoft:toggle("soft_predict", "Use prediction (Targeting tab values)", false)
K.TabSoft:section("Soft FOV")
K.TabSoft:slider("soft_fov", "Soft FOV radius", 10, 500, 80, 1, " px")
K.TabSoft:toggle("soft_showfov", "Show soft FOV circle", true)
K.TabSoft:color("soft_fovcolor", "Soft FOV color", Color3.fromRGB(255, 160, 200))
K.TabSoft:section("Tuning")
K.TabSoft:slider("soft_strength", "Assist strength (% of your movement)", 1, 200, 35, 1, "%")
K.TabSoft:slider("soft_maxstep", "Max assist per frame", 1, 60, 12, 1, " px")
K.TabSoft:slider("soft_deadzone", "Deadzone around target", 0, 40, 4, 1, " px")
K.TabSoft:slider("soft_minmove", "Min mouse movement to assist", 0, 20, 1, 0.5, " px")
K.TabSoft:toggle("soft_toward", "Only when moving toward target", true)
K.TabSoft:slider("soft_jitter", "Humanize jitter", 0, 3, 0.5, 0.1, " px")

-- Triggerbot
K.TabTrig:section("Triggerbot")
K.TabTrig:note(K.HAS_CLICK and "mouse1click detected." or "mouse1click NOT detected on this executor: triggerbot is disabled.", 30)
K.TabTrig:toggle("trig_enabled", "Enabled", false)
K.TabTrig:bind("hk_trig", "Toggle hotkey", "None")
K.TabTrig:dropdown("trig_mode", "Activation", { "Always", "Hold" }, "Always")
K.TabTrig:bind("trig_key", "Hold key", "LeftAlt")
K.TabTrig:slider("trig_delay", "Delay after target is under cursor", 0, 500, 80, 5, " ms")
K.TabTrig:slider("trig_interval", "Minimum time between clicks", 30, 1000, 120, 10, " ms")
K.TabTrig:note("Uses the team check, whitelist, ForceField check, wall-check ignore list and max distance from the Targeting tab.", 44)

-- Targeting (shared by aimbot, soft aim, triggerbot)
K.TabTgt:section("Checks")
K.TabTgt:toggle("tgt_team", "Team check", true)
K.TabTgt:input("Team attribute override", "e.g. TeamId", "tgt_teamattr", "")
K.TabTgt:note("Leave the override empty for auto-detect (Team objects, TeamColor, common attributes and value objects). If a game still fails, Settings > Print team detection shows what it sees.", 56)
K.TabTgt:toggle("tgt_ff", "Skip targets with a ForceField", false)
K.TabTgt:note("Looks for a ForceField instance on the character. Whether a game marks spawn protection that way is unknown, so test it. Whitelisted players (Players tab) are always skipped.", 56)
K.TabTgt:toggle("tgt_wall", "Wall check", true)
K.TabTgt:input("Wall check ignore names", "glass,hitbox", "tgt_ignorenames", "", K.parseIgnore)
K.TabTgt:note("Comma-separated part names (not case sensitive). Rays pass through parts with those names, in wall check, ESP visibility and the triggerbot.", 44)
K.TabTgt:slider("tgt_maxdist", "Max target distance", 50, 5000, 1000, 50, " studs")
K.TabTgt:section("Prediction")
K.TabTgt:toggle("pred_on", "Aimbot prediction", false)
K.TabTgt:slider("pred_lead", "Lead time", 0, 0.5, 0.1, 0.01, " s")
K.TabTgt:slider("pred_proj", "Projectile speed (0 = hitscan)", 0, 3000, 0, 10, " studs/s")
K.TabTgt:toggle("pred_gravity", "Gravity compensation (projectiles)", false)
K.TabTgt:toggle("pred_ping", "Add half of ping to lead time", false)

-- ESP
K.TabVis:section("ESP")
K.TabVis:note(K.HAS_DRAWING and "Drawing API detected." or "Drawing API NOT detected on this executor: ESP, boxes, snapline, FOV circles and radar are disabled.", 30)
K.TabVis:toggle("esp_enabled", "ESP enabled", false)
K.TabVis:bind("hk_esp", "Toggle hotkey", "None")
K.TabVis:toggle("esp_team", "Team check (hide teammates)", true)
K.TabVis:slider("esp_maxdist", "Max distance", 50, 5000, 1500, 50, " studs")
K.TabVis:slider("esp_textsize", "Text size", 10, 24, 13, 1, "")
K.TabVis:section("Colors")
K.TabVis:dropdown("esp_colormode", "Color mode", { "Static", "Team", "Rainbow" }, "Static")
K.TabVis:color("esp_color", "Static color", Color3.fromRGB(255, 255, 255))
K.TabVis:toggle("esp_visonly", "Visibility coloring (overrides color mode)", false)
K.TabVis:color("esp_viscolor", "Visible color", Color3.fromRGB(80, 255, 130))
K.TabVis:color("esp_hidcolor", "Blocked color", Color3.fromRGB(255, 70, 70))
K.TabVis:toggle("esp_hltarget", "Highlight current aimbot target", true)
K.TabVis:color("esp_targetcolor", "Target highlight color", Color3.fromRGB(255, 215, 0))
K.TabVis:section("Elements")
K.TabVis:toggle("esp_box", "Box", false)
K.TabVis:dropdown("esp_boxstyle", "Box style", { "Full", "Corners" }, "Full")
K.TabVis:toggle("esp_boxfill", "Fill box", false)
K.TabVis:slider("esp_boxfillalpha", "Fill opacity", 0.05, 1, 0.15, 0.05, "")
K.TabVis:toggle("esp_name", "Name", true)
K.TabVis:dropdown("esp_namemode", "Name source", { "Display", "Username" }, "Display")
K.TabVis:toggle("esp_tool", "Held tool name (under the name)", false)
K.TabVis:toggle("esp_health", "Health bar", true)
K.TabVis:toggle("esp_dist", "Distance (studs)", true)
K.TabVis:toggle("esp_skeleton", "Skeleton", true)
K.TabVis:toggle("esp_headdot", "Head dot", false)
K.TabVis:slider("esp_headsize", "Head dot size", 2, 8, 3, 1, " px")
K.TabVis:toggle("esp_tracers", "Tracers", false)
K.TabVis:dropdown("esp_tracerorigin", "Tracer origin", { "Bottom", "Center", "Mouse" }, "Bottom")
K.TabVis:section("Distance fade")
K.TabVis:toggle("esp_fade", "Fade ESP with distance", false)
K.TabVis:slider("esp_fademin", "Opacity at max distance", 0.1, 1, 0.3, 0.05, "")
K.TabVis:section("Off-screen arrows")
K.TabVis:note(K.HAS_TRIANGLE and "Triangle drawing detected." or "Triangle drawing NOT detected on this executor: off-screen arrows are disabled.", 30)
K.TabVis:toggle("esp_arrows", "Arrows toward players you cannot see", false)
K.TabVis:slider("esp_arrowradius", "Ring radius", 50, 600, 220, 5, " px")
K.TabVis:slider("esp_arrowsize", "Arrow size", 8, 30, 14, 1, " px")
K.TabVis:section("Target snapline")
K.TabVis:toggle("esp_snapline", "Line from cursor to the locked target", false)
K.TabVis:color("esp_snapcolor", "Snapline color", Color3.fromRGB(255, 215, 0))
K.TabVis:section("Radar")
K.TabVis:note("Top-down minimap, up = where your camera looks. Uses the ESP team check and the whitelist hide option.", 30)
K.TabVis:toggle("radar_on", "Radar enabled", false)
K.TabVis:bind("hk_radar", "Toggle hotkey", "None")
K.TabVis:dropdown("radar_pos", "Corner", K.CORNERS, "Top right")
K.TabVis:slider("radar_size", "Size", 80, 300, 140, 5, " px")
K.TabVis:slider("radar_range", "Range", 50, 1000, 250, 10, " studs")
K.TabVis:toggle("radar_teamcolors", "Use team colors", false)
K.TabVis:color("radar_color", "Dot color", Color3.fromRGB(255, 80, 80))

-- Chams
K.TabCham:section("Chams")
K.TabCham:note("Uses Highlight instances, so it works without the Drawing API. Roblox only renders about 31 Highlights at once, so on big servers the farthest players may go without chams. Uses the ESP team check and max distance.", 56)
K.TabCham:toggle("chams_on", "Chams enabled", false)
K.TabCham:bind("hk_chams", "Toggle hotkey", "None")
K.TabCham:dropdown("chams_depth", "Visibility", { "Through walls", "Occluded" }, "Through walls")
K.TabCham:slider("chams_fillalpha", "Fill opacity", 0, 1, 0.5, 0.05, "")
K.TabCham:slider("chams_outlinealpha", "Outline opacity", 0, 1, 1, 0.05, "")
K.TabCham:section("Colors")
K.TabCham:toggle("chams_follow", "Use ESP colors (color mode, visibility, target highlight)", true)
K.TabCham:color("chams_fill", "Fill color (when not using ESP colors)", Color3.fromRGB(255, 128, 191))
K.TabCham:color("chams_outline", "Outline color (when not using ESP colors)", Color3.fromRGB(255, 255, 255))

-- Overlay
K.TabOver:section("Crosshair")
K.TabOver:note(K.HAS_DRAWING and "Drawn at the centre of the screen with the Drawing API." or "Drawing API NOT detected on this executor: the crosshair is disabled.", 30)
K.TabOver:toggle("ch_on", "Custom crosshair", false)
K.TabOver:bind("hk_ch", "Toggle hotkey", "None")
K.TabOver:color("ch_color", "Color", Color3.fromRGB(255, 255, 255))
K.TabOver:slider("ch_len", "Line length", 2, 40, 8, 1, " px")
K.TabOver:slider("ch_gap", "Center gap", 0, 30, 4, 1, " px")
K.TabOver:slider("ch_thick", "Thickness", 1, 4, 1, 1, " px")
K.TabOver:toggle("ch_outline", "Black outline", true)
K.TabOver:toggle("ch_dot", "Center dot", false)
K.TabOver:section("Target info")
K.TabOver:note("A small panel with name, health, distance and held tool of the player the aimbot or soft aim has locked. It only shows while something is locked.", 44)
K.TabOver:toggle("tinfo_on", "Show target info panel", true)
K.TabOver:dropdown("tinfo_pos", "Panel position", K.PANEL_POSITIONS, "Under crosshair", function(v)
	K.placeFrame(K.InfoPanel, v)
end)
K.TabOver:section("Performance")
K.TabOver:toggle("perf_on", "Show FPS and ping readout", false, function(v)
	K.PerfFrame.Visible = v
end)
K.TabOver:toggle("perf_clock", "Add the clock", false)
K.TabOver:dropdown("perf_pos", "Readout position", K.PANEL_POSITIONS, "Top left", function(v)
	K.placeFrame(K.PerfFrame, v)
end)

-- Misc
K.TabMisc:section("Movement")
K.TabMisc:toggle("misc_ws_on", "Walkspeed", false)
K.TabMisc:slider("misc_ws", "Walkspeed value", 0, 300, 50, 1, "")
K.TabMisc:toggle("misc_jp_on", "Jump power", false)
K.TabMisc:slider("misc_jp", "Jump power value", 0, 500, 100, 1, "")
K.TabMisc:toggle("misc_infjump", "Infinite jump", false)
K.TabMisc:note("Turning a toggle off restores the value the game had. Games that re-set these every frame are overridden each frame while enabled.", 44)
K.TabMisc:section("Fly and noclip")
K.TabMisc:toggle("fly_on", "Fly", false)
K.TabMisc:bind("hk_fly", "Toggle hotkey", "None")
K.TabMisc:slider("fly_speed", "Fly speed", 5, 300, 60, 1, " studs/s")
K.TabMisc:note("Fly: WASD moves along the camera direction, Space up, Left Ctrl down. It moves your root part by CFrame each frame.", 44)
K.TabMisc:toggle("noclip_on", "Noclip", false)
K.TabMisc:bind("hk_noclip", "Toggle hotkey", "None")
K.TabMisc:section("Camera")
K.TabMisc:toggle("misc_fov_on", "Field of view override", false)
K.TabMisc:slider("misc_fov", "Field of view", 30, 120, 70, 1, " deg")
K.TabMisc:note("Turning it off restores the FOV the game had. A game that zooms by itself is overridden while this is on.", 30)
K.TabMisc:section("World")
K.TabMisc:toggle("world_fullbright", "Fullbright", false)
K.TabMisc:bind("hk_fullbright", "Toggle hotkey", "None")
K.TabMisc:toggle("world_nofog", "No fog", false)
K.TabMisc:note("Both put the game's own lighting values back when turned off or on unload. The fullbright values are uncalibrated starting points.", 44)
K.TabMisc:section("Teleport")
K.TabMisc:toggle("tp_on", "Click teleport", false)
K.TabMisc:bind("hk_tp", "Toggle hotkey", "None")
K.TabMisc:bind("tp_key", "Hold this key, then click", "LeftControl")
K.TabMisc:note("Teleports you to the point you click. A game with server-side position checks may rubber-band you back; that is unknown per game.", 44)

---------------------------------------------------------------------------------------------
-- Configs, autoload, per-game profiles
---------------------------------------------------------------------------------------------
function K.ensureDir()
	for _, d in ipairs({ K.CONFIG_ROOT, K.CONFIG_DIR, K.PLACE_DIR }) do
		if not isfolder(d) then
			makefolder(d)
		end
	end
end

function K.listConfigs()
	if not K.HAS_FS then
		return {}
	end
	local out = {}
	local ok = pcall(function()
		K.ensureDir()
		for _, p in ipairs(listfiles(K.CONFIG_DIR)) do
			local n = tostring(p):match("([^/\\]+)%.json$")
			if n then
				table.insert(out, n)
			end
		end
	end)
	if not ok then
		return {}
	end
	table.sort(out)
	return out
end

function K.serializeConfig()
	local values = {}
	for k, v in pairs(Cfg) do
		if typeof(v) == "Color3" then
			values[k] = { math.floor(v.R * 255 + 0.5), math.floor(v.G * 255 + 0.5), math.floor(v.B * 255 + 0.5) }
		else
			values[k] = v
		end
	end
	return K.HttpService:JSONEncode({ version = 1, values = values })
end

function K.applyConfig(json)
	local ok, data = pcall(function()
		return K.HttpService:JSONDecode(json)
	end)
	if not ok or type(data) ~= "table" or type(data.values) ~= "table" then
		return false, "not a valid config"
	end
	local applied, rejected = 0, 0
	for k, v in pairs(data.values) do
		local setter = Setters[k]
		if setter and setter(v) then
			applied += 1
		else
			rejected += 1
		end
	end
	return true, applied, rejected
end

function K.readAutoloadName()
	if not isfile(K.AUTOLOAD_FILE) then
		return nil
	end
	local n = K.sanitizeName(readfile(K.AUTOLOAD_FILE))
	return n ~= "" and n or nil
end

-- Settings
K.TabSet:section("Theme")
K.TabSet:dropdown("ui_theme", "Window theme", K.THEME_NAMES, "Dark", K.applyTheme)
K.TabSet:dropdown(nil, "Accent preset", K.ACCENT_NAMES, nil, function(name)
	local c = K.ACCENT_PRESETS[name]
	if c then
		Setters.accent(c)
	end
end)
K.TabSet:color("accent", "Accent color", Color3.fromRGB(255, 128, 191), K.fireAccent)
K.TabSet:bind("menu_key", "Menu toggle key", "RightShift")
K.TabSet:slider("ui_opacity", "Menu opacity", 30, 100, 100, 1, "%", K.applyOpacity)
K.TabSet:slider("ui_scale", "Menu scale", 60, 140, 100, 5, "%", function(v)
	K.applyScale(v / 100)
end)
K.TabSet:section("Status HUD")
K.TabSet:toggle("hud_on", "Show status HUD", true, function(v)
	K.HUD.Visible = v
end)
K.TabSet:dropdown("hud_pos", "HUD corner", K.CORNERS, "Bottom left", K.placeHud)
K.TabSet:toggle("hud_onlyon", "Only list enabled features", false)
K.TabSet:section("Configs")
K.cfgName = K.TabSet:input("Config name", "name to save as")
K.cfgDrop = K.TabSet:dropdown(nil, "Saved configs", {}, nil)
function K.refreshCfgs()
	K.cfgDrop:setOptions(K.listConfigs(), true)
end
K.TabSet:button("Save config", function()
	if not K.HAS_FS then
		return K.notify("executor has no filesystem functions")
	end
	local name = K.sanitizeName(K.cfgName.Text)
	if name == "" then
		name = K.cfgDrop.value or ""
	end
	if name == "" then
		return K.notify("type a config name first")
	end
	K.ensureDir()
	writefile(K.CONFIG_DIR .. "/" .. name .. ".json", K.serializeConfig())
	K.refreshCfgs()
	K.cfgDrop:set(name)
	K.notify("saved: " .. name)
end)
K.TabSet:button("Load selected config", function()
	if not K.HAS_FS then
		return K.notify("executor has no filesystem functions")
	end
	local name = K.cfgDrop.value
	if not name then
		return K.notify("no config selected")
	end
	local path = K.CONFIG_DIR .. "/" .. name .. ".json"
	if not isfile(path) then
		K.refreshCfgs()
		return K.notify("file is gone: " .. name)
	end
	local ok, a, b = K.applyConfig(readfile(path))
	if not ok then
		return K.notify(a)
	end
	K.notify(("loaded %s (%d applied, %d ignored)"):format(name, a, b))
end)
K.TabSet:button("Delete selected config", function()
	if not K.HAS_FS or not K.HAS_DELFILE then
		return K.notify("executor has no delfile")
	end
	local name = K.cfgDrop.value
	if not name then
		return K.notify("no config selected")
	end
	delfile(K.CONFIG_DIR .. "/" .. name .. ".json")
	K.refreshCfgs()
	K.notify("deleted: " .. name)
end)
K.TabSet:button("Refresh config list", function()
	K.refreshCfgs()
	K.notify("found " .. #K.cfgDrop.options .. " config(s)")
end)
K.TabSet:button("Reset everything to defaults", function()
	for id, def in pairs(Defaults) do
		Setters[id](def)
	end
	K.notify("defaults restored")
end)

K.TabSet:section("Share config (clipboard)", true)
K.TabSet:note("Export copies your settings as text you can send to someone. Paste their text into the box and press Import to apply it.", 44)
K.shareBox = K.TabSet:input("Config text", "paste here")
function K.importText(text, source)
	if text:match("^%s*$") then
		return K.notify(source .. " is empty")
	end
	local ok, a, b = K.applyConfig(text)
	if not ok then
		return K.notify(a)
	end
	K.notify(("imported (%d applied, %d ignored)"):format(a, b))
end
K.TabSet:button("Export current settings", function()
	local json = K.serializeConfig()
	if K.HAS_SETCLIP then
		setclipboard(json)
		K.notify("config copied to the clipboard")
	else
		K.shareBox.Text = json
		K.notify("no setclipboard here: config is in the box, copy it from there")
	end
end)
K.TabSet:button("Import text from the box", function()
	K.importText(K.shareBox.Text, "the box")
end)
if K.HAS_GETCLIP then
	K.TabSet:button("Import from clipboard", function()
		K.importText(tostring(getclipboard()), "the clipboard")
	end)
end

K.TabSet:section("Autoload and per-game profile", true)
K.TabSet:note(("On execute, this game's profile (PlaceId %s) loads if it exists, otherwise the autoload config does."):format(tostring(game.PlaceId)), 44)
K.TabSet:button("Set selected config as autoload", function()
	if not K.HAS_FS then
		return K.notify("executor has no filesystem functions")
	end
	local name = K.cfgDrop.value
	if not name then
		return K.notify("no config selected")
	end
	K.ensureDir()
	writefile(K.AUTOLOAD_FILE, name)
	K.notify("autoload: " .. name)
end)
K.TabSet:button("Clear autoload", function()
	if not K.HAS_FS then
		return K.notify("executor has no filesystem functions")
	end
	if not isfile(K.AUTOLOAD_FILE) then
		return K.notify("no autoload set")
	end
	if K.HAS_DELFILE then
		delfile(K.AUTOLOAD_FILE)
	else
		writefile(K.AUTOLOAD_FILE, "")
	end
	K.notify("autoload cleared")
end)
K.TabSet:button("Save current settings as this game's profile", function()
	if not K.HAS_FS then
		return K.notify("executor has no filesystem functions")
	end
	K.ensureDir()
	writefile(K.PLACE_FILE, K.serializeConfig())
	K.notify("saved profile for PlaceId " .. tostring(game.PlaceId))
end)
K.TabSet:button("Delete this game's profile", function()
	if not K.HAS_FS or not K.HAS_DELFILE then
		return K.notify("executor has no delfile")
	end
	if not isfile(K.PLACE_FILE) then
		return K.notify("no profile for this game")
	end
	delfile(K.PLACE_FILE)
	K.notify("profile deleted")
end)

K.TabSet:section("Executor support", true)
K.TabSet:note(("Drawing: %s   |   Triangle: %s   |   mousemoverel: %s   |   mouse1click: %s   |   filesystem: %s   |   clipboard: %s   |   HTTP: %s"):format(
	K.HAS_DRAWING and "yes" or "NO", K.HAS_TRIANGLE and "yes" or "NO", K.HAS_MOUSEMOVE and "yes" or "NO",
	K.HAS_CLICK and "yes" or "NO", K.HAS_FS and "yes" or "NO", K.HAS_SETCLIP and "yes" or "NO", K.HAS_HTTP and "yes" or "NO"), 58)
K.refreshCfgs()
K.renderTabs()

---------------------------------------------------------------------------------------------
-- Game-side helpers
---------------------------------------------------------------------------------------------
K.RayParams = RaycastParams.new()
K.RayParams.FilterType = Enum.RaycastFilterType.Exclude
K.RayParams.IgnoreWater = true

-- Team detection. Roblox Team objects are only one of the ways games mark teams, so several sources
-- are tried in order. The first source on which YOUR player has a value decides; teammates are the
-- players with the same value on that same source. No source for you = free-for-all = nobody is a teammate.
K.TEAM_ATTRS = { "Team", "TeamName", "TeamColor", "TeamId", "team", "teamId" }
K.TEAM_VALUES = { "Team", "TeamName", "TeamColor" }

function K.normKey(v)
	if v == nil then
		return nil
	end
	if typeof(v) == "Instance" then
		return v
	end
	local s = tostring(v)
	return s ~= "" and s or nil
end

function K.attrKey(inst, names)
	for _, n in ipairs(names) do
		local k = K.normKey(inst:GetAttribute(n))
		if k ~= nil then
			return k
		end
	end
	return nil
end

function K.valueKey(inst, names)
	for _, n in ipairs(names) do
		local c = inst:FindFirstChild(n)
		if c and c:IsA("ValueBase") then
			local k = K.normKey(c.Value)
			if k ~= nil then
				return k
			end
		end
	end
	return nil
end

K.TEAM_SOURCES = {
	{ "Team object", function(p) return p.Team end },
	{ "TeamColor (not neutral)", function(p) if not p.Neutral then return p.TeamColor end return nil end },
	{ "Player attribute", function(p) return K.attrKey(p, K.TEAM_ATTRS) end },
	{ "Character attribute", function(p) return p.Character and K.attrKey(p.Character, K.TEAM_ATTRS) end },
	{ "Player value object", function(p) return K.valueKey(p, K.TEAM_VALUES) end },
	{ "Character value object", function(p) return p.Character and K.valueKey(p.Character, K.TEAM_VALUES) end },
	{ "Leaderstats value", function(p)
		local ls = p:FindFirstChild("leaderstats")
		return ls and K.valueKey(ls, K.TEAM_VALUES)
	end },
}

-- a user-named attribute / value object, looked up on the player, then on the character
function K.customTeamKey(p, name)
	local v = p:GetAttribute(name)
	local ch = p.Character
	if v == nil and ch then
		v = ch:GetAttribute(name)
	end
	if v == nil then
		local ls = p:FindFirstChild("leaderstats")
		local c = p:FindFirstChild(name) or (ch and ch:FindFirstChild(name)) or (ls and ls:FindFirstChild(name))
		if c and c:IsA("ValueBase") then
			v = c.Value
		end
	end
	return K.normKey(v)
end

function K.sameTeam(plr)
	local custom = Cfg.tgt_teamattr
	if custom and custom ~= "" then
		local mine = K.customTeamKey(K.LocalPlayer, custom)
		return mine ~= nil and mine == K.customTeamKey(plr, custom)
	end
	for _, src in ipairs(K.TEAM_SOURCES) do
		local mine = K.normKey(src[2](K.LocalPlayer))
		if mine ~= nil then
			return mine == K.normKey(src[2](plr))
		end
	end
	return false
end

K.TabSet:section("Tools")
K.TabSet:button("Print team detection to console", function()
	print(K.LOG .. "team detection, override = '" .. tostring(Cfg.tgt_teamattr) .. "'")
	for _, plr in ipairs(K.Players:GetPlayers()) do
		local parts = {}
		for _, src in ipairs(K.TEAM_SOURCES) do
			table.insert(parts, src[1] .. "=" .. tostring(K.normKey(src[2](plr))))
		end
		if Cfg.tgt_teamattr ~= "" then
			table.insert(parts, "override=" .. tostring(K.customTeamKey(plr, Cfg.tgt_teamattr)))
		end
		print(("%s%s%s | teammate=%s | %s"):format(
			K.LOG, plr.Name, plr == K.LocalPlayer and " (you)" or "", tostring(plr ~= K.LocalPlayer and K.sameTeam(plr)), table.concat(parts, "; ")))
	end
	K.notify("team info printed to the console")
end)

-- deep dump: lists everything on each player and character that could carry a team marker
function K.describeInst(inst)
	local v = inst:IsA("ValueBase") and (" = " .. tostring(inst.Value)) or ""
	return inst.ClassName .. " '" .. inst.Name .. "'" .. v
end

function K.dumpPlayer(plr)
	print(K.LOG .. "---- " .. plr.Name .. (plr == K.LocalPlayer and " (you)" or ""))
	for k, v in pairs(plr:GetAttributes()) do
		print(K.LOG .. "  player attribute " .. k .. " = " .. tostring(v))
	end
	for _, c in ipairs(plr:GetChildren()) do
		print(K.LOG .. "  player child: " .. K.describeInst(c))
		if c.Name == "leaderstats" then
			for _, s in ipairs(c:GetChildren()) do
				print(K.LOG .. "    leaderstats: " .. K.describeInst(s))
			end
		end
	end
	local ch = plr.Character
	if not ch then
		return print(K.LOG .. "  no character")
	end
	print(K.LOG .. "  character parent: " .. tostring(ch.Parent and ch.Parent:GetFullName()))
	for k, v in pairs(ch:GetAttributes()) do
		print(K.LOG .. "  character attribute " .. k .. " = " .. tostring(v))
	end
	local kids = ch:GetChildren()
	for i = 1, math.min(#kids, 40) do
		print(K.LOG .. "  character child: " .. K.describeInst(kids[i]))
	end
	if #kids > 40 then
		print(K.LOG .. "  ... " .. (#kids - 40) .. " more character children not shown")
	end
end

K.TabSet:button("Dump player data to console (find the team source)", function()
	local teams = game:GetService("Teams"):GetChildren()
	print(K.LOG .. "Teams service children: " .. #teams)
	for _, t in ipairs(teams) do
		print(K.LOG .. "  team: " .. t.Name)
	end
	K.dumpPlayer(K.LocalPlayer)
	local shown = 0
	for _, plr in ipairs(K.Players:GetPlayers()) do
		if plr ~= K.LocalPlayer and shown < 11 then
			shown += 1
			K.dumpPlayer(plr)
		end
	end
	K.notify("player data printed to the console")
end)

-- Whitelist: UserId -> name. Mirrored into Cfg.wl_ids so it travels with configs and per-game profiles.
K.Whitelist = {}
K.FriendCache = {} -- userId -> bool, filled lazily because IsFriendsWith yields

function K.isFriend(plr)
	local id = plr.UserId
	local cached = K.FriendCache[id]
	if cached == nil then
		K.FriendCache[id] = false
		task.spawn(function()
			local ok, res = pcall(function()
				return K.LocalPlayer:IsFriendsWith(id)
			end)
			if not K.Unloaded then
				K.FriendCache[id] = ok and res == true
			end
		end)
		return false
	end
	return cached
end

function K.isWhitelisted(plr)
	if K.Whitelist[plr.UserId] ~= nil then
		return true
	end
	return Cfg.wl_friends == true and K.isFriend(plr)
end

function K.otherPlayerNames()
	local out = {}
	for _, p in ipairs(K.Players:GetPlayers()) do
		if p ~= K.LocalPlayer then
			table.insert(out, p.Name)
		end
	end
	table.sort(out)
	return out
end

function K.playerFromDrop(drop)
	local n = drop.value
	local p = n and K.Players:FindFirstChild(n)
	if p and p:IsA("Player") then
		return p
	end
	return nil
end

function K.getCursor(cam)
	if K.UIS.MouseBehavior == Enum.MouseBehavior.LockCenter then
		return cam.ViewportSize / 2
	end
	return K.UIS:GetMouseLocation()
end

K.pingCache, K.pingStamp = 0, 0
function K.getPingSeconds()
	local now = os.clock()
	if now - K.pingStamp > 0.5 then
		K.pingStamp = now
		local ok, ms = pcall(function()
			return K.Stats.Network.ServerStatsItem["Data Ping"]:GetValue()
		end)
		K.pingCache = (ok and K.isFiniteNumber(ms)) and ms / 1000 or 0
	end
	return K.pingCache
end

function K.buildCtx(cam)
	local lchar = K.LocalPlayer.Character
	local lroot = lchar and lchar:FindFirstChild("HumanoidRootPart")
	return {
		cam = cam,
		camPos = cam.CFrame.Position,
		cursor = K.getCursor(cam),
		viewport = cam.ViewportSize,
		origin = lroot and lroot.Position or cam.CFrame.Position,
		lchar = lchar,
	}
end

-- velocity tracking from position history (does not rely on replicated velocity)
K.Vel = {}
function K.trackVelocities(dt)
	for _, plr in ipairs(K.Players:GetPlayers()) do
		if plr ~= K.LocalPlayer then
			local root = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
			if root and K.isPlausibleVec(root.Position) then
				local rec = K.Vel[plr]
				local p = root.Position
				if not rec or rec.root ~= root then
					K.Vel[plr] = { root = root, pos = p, vel = Vector3.zero }
				else
					rec.vel = K.stepVelocity(rec.vel, rec.pos, p, dt, K.VEL_SMOOTH_ALPHA)
					rec.pos = p
				end
			else
				K.Vel[plr] = nil
			end
		end
	end
end
function K.velocityOf(plr)
	local rec = K.Vel[plr]
	return rec and rec.vel or Vector3.zero
end

-- a part a ray should pass through: non-colliding, (almost) invisible, or named in the ignore list
function K.isIgnorable(inst)
	if inst:IsA("Terrain") then
		return false
	end
	if inst.CanCollide == false or inst.Transparency >= 0.95 then
		return true
	end
	return next(K.IgnoreNames) ~= nil and K.IgnoreNames[inst.Name:lower()] == true
end

-- casts a ray, skipping ignorable parts. Returns (instance, exhausted):
--   the first blocking part, or a part of targetChar if reached first, or nil when nothing was hit.
--   exhausted = true when the pass limit ran out (treated as blocked by callers).
function K.castThrough(ctx, origin, dir, targetChar)
	local filter = { ctx.cam }
	if ctx.lchar then
		table.insert(filter, ctx.lchar)
	end
	K.RayParams.FilterDescendantsInstances = filter
	for _ = 1, K.MAX_RAY_PASSES do
		local hit = workspace:Raycast(origin, dir, K.RayParams)
		if not hit then
			return nil, false
		end
		local inst = hit.Instance
		if targetChar and inst:IsDescendantOf(targetChar) then
			return inst, false
		end
		if K.isIgnorable(inst) then
			table.insert(filter, inst)
			K.RayParams.FilterDescendantsInstances = filter
		else
			return inst, false
		end
	end
	return nil, true
end

function K.hasLineOfSight(ctx, targetPos, targetChar)
	local inst, exhausted = K.castThrough(ctx, ctx.camPos, targetPos - ctx.camPos, targetChar)
	if exhausted then
		return false
	end
	return inst == nil or inst:IsDescendantOf(targetChar)
end

function K.candidateParts(char, mode)
	local names = K.PART_SETS[mode] or K.PART_SETS.Head
	local out = {}
	if mode == "Torso" then
		for _, n in ipairs(names) do
			local p = char:FindFirstChild(n)
			if p and p:IsA("BasePart") then
				out[1] = p
				break
			end
		end
		return out
	end
	for _, n in ipairs(names) do
		local p = char:FindFirstChild(n)
		if p and p:IsA("BasePart") then
			table.insert(out, p)
		end
	end
	return out
end

K.HeadRoll = {} -- plr -> bool, rolled once per acquisition for "Hit chance" part switching

-- returns {player, part, pos, screen, cursorDist, studs, health} or nil
function K.evaluate(plr, o, ctx)
	local char = plr.Character
	if not char then
		return nil
	end
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char:FindFirstChild("HumanoidRootPart")
	if not hum or not root or hum.Health <= 0 or not K.isPlausibleVec(root.Position) then
		return nil
	end
	if K.isWhitelisted(plr) then
		return nil
	end
	if o.team and K.sameTeam(plr) then
		return nil
	end
	if Cfg.tgt_ff and char:FindFirstChildOfClass("ForceField") then
		return nil
	end
	local studs = (root.Position - ctx.origin).Magnitude
	if studs > o.maxStuds then
		return nil
	end
	local offset = Vector3.zero
	if o.predict then
		local lead = Cfg.pred_lead
		if Cfg.pred_ping then
			lead += K.getPingSeconds() * 0.5
		end
		local g = Cfg.pred_gravity and workspace.Gravity or 0
		offset = K.predictOffset(K.velocityOf(plr), studs, lead, Cfg.pred_proj, g)
	end
	local headRoll = false
	if o.switch == "Hit chance" then
		local r = K.HeadRoll[plr]
		if r == nil then
			r = math.random() * 100 < Cfg.aim_headchance
			K.HeadRoll[plr] = r
		end
		headRoll = r
	end
	local partMode = K.resolvePartMode(o.part, o.switch, studs, Cfg.aim_headdist, headRoll)
	local best
	for _, part in ipairs(K.candidateParts(char, partMode)) do
		local pos = part.Position + offset
		if K.isPlausibleVec(pos) then
			local sp, on = ctx.cam:WorldToViewportPoint(pos)
			if on then
				local s2 = Vector2.new(sp.X, sp.Y)
				local d = (s2 - ctx.cursor).Magnitude
				if d <= o.fov and (not best or d < best.cursorDist) then
					if not o.wall or K.hasLineOfSight(ctx, pos, char) then
						best = {
							player = plr, part = part, pos = pos, screen = s2,
							cursorDist = d, studs = studs, health = hum.Health,
						}
					end
				end
			end
		end
	end
	return best
end

function K.selectTarget(o, ctx, prefer)
	if prefer and prefer.Parent then
		local o2 = table.clone(o)
		o2.fov = o.fov * K.STICKY_FOV_MULT
		local t = K.evaluate(prefer, o2, ctx)
		if t then
			return t
		end
	end
	local best
	for _, plr in ipairs(K.Players:GetPlayers()) do
		if plr ~= K.LocalPlayer then
			local t = K.evaluate(plr, o, ctx)
			if t and (not best or K.isBetterTarget(o.priority, t, best)) then
				best = t
			end
		end
	end
	return best
end

-- current target shared by aimbot / soft aim, read by ESP highlight, radar and the snapline (reset every frame)
local Target: { player: Player?, screen: Vector2? } = { player = nil, screen = nil }

---------------------------------------------------------------------------------------------
-- Spectate (any player)
---------------------------------------------------------------------------------------------
K.Spectating = nil -- Player being spectated

function K.playerHumanoid(plr)
	local ch = plr and plr.Character
	return ch and ch:FindFirstChildOfClass("Humanoid")
end

function K.stopSpectate()
	if not K.Spectating then
		return
	end
	K.Spectating = nil
	local cam = workspace.CurrentCamera
	local hum = K.playerHumanoid(K.LocalPlayer)
	if cam and hum then
		cam.CameraSubject = hum
	end
end

function K.spectatePlayer(plr)
	if not plr or plr == K.LocalPlayer or plr.Parent ~= K.Players then
		return false
	end
	K.Spectating = plr
	return true
end

-- runs every frame at camera priority: keeps the subject on the target through respawns
function K.runSpectate()
	if not K.Spectating then
		return
	end
	if K.Spectating.Parent ~= K.Players then
		K.stopSpectate()
		K.notify("spectate target left")
		return
	end
	local cam = workspace.CurrentCamera
	local hum = K.playerHumanoid(K.Spectating)
	if cam and hum and cam.CameraSubject ~= hum then
		cam.CameraSubject = hum
	end
end

---------------------------------------------------------------------------------------------
-- Players tab (whitelist) and Misc > Spectate / Session
---------------------------------------------------------------------------------------------
K.initialNames = K.otherPlayerNames()

-- teleports you to a spot four studs behind the target's root part (can clip into walls: unknown per game)
function K.teleportToPlayer(plr)
	local root = K.LocalPlayer.Character and K.LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
	local hum = K.playerHumanoid(K.LocalPlayer)
	if not root or not hum or hum.Health <= 0 then
		return K.notify("your character is not ready")
	end
	if K.Spectating then
		return K.notify("stop spectating first")
	end
	local troot = plr and plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
	if not troot or not K.isPlausibleVec(troot.Position) then
		return K.notify("that player has no character right now")
	end
	local dest = (troot.CFrame * CFrame.new(0, 0, 4)).Position
	if not K.isPlausibleVec(dest) then
		return K.notify("teleport target looks invalid")
	end
	root.CFrame = CFrame.new(dest) * (root.CFrame - root.CFrame.Position)
	root.AssemblyLinearVelocity = Vector3.zero
	K.notify("teleported to " .. plr.Name)
end

K.TabPlayers:section("Selected player")
K.TabPlayers:note("Pick a player, then whitelist, teleport to or spectate them. Whitelisted players are never targeted by the aimbot, soft aim or triggerbot.", 44)
K.wlDrop = K.TabPlayers:dropdown(nil, "Player", K.initialNames, K.initialNames[1])
K.WlLabel = nil -- assigned below, after the rows that come first

function K.refreshWhitelistLabel()
	if not K.WlLabel then
		return
	end
	local names = {}
	for id, name in pairs(K.Whitelist) do
		table.insert(names, name ~= "" and name or tostring(id))
	end
	table.sort(names)
	K.WlLabel.Text = #names == 0 and "The whitelist is empty." or (#names .. " whitelisted: " .. table.concat(names, ", "))
end
function K.commitWhitelist()
	Cfg.wl_ids = K.formatWhitelist(K.Whitelist)
	K.refreshWhitelistLabel()
end

K.TabPlayers:button("Add selected player", function()
	local p = K.playerFromDrop(K.wlDrop)
	if not p then
		return K.notify("pick a player first")
	end
	K.Whitelist[p.UserId] = p.Name
	K.commitWhitelist()
	K.notify("whitelisted " .. p.Name)
end)
K.TabPlayers:button("Remove selected player", function()
	local p = K.playerFromDrop(K.wlDrop)
	if not p then
		return K.notify("pick a player first")
	end
	if K.Whitelist[p.UserId] == nil then
		return K.notify(p.Name .. " is not whitelisted")
	end
	K.Whitelist[p.UserId] = nil
	K.commitWhitelist()
	K.notify("removed " .. p.Name)
end)
K.TabPlayers:button("Teleport to selected player", function()
	local p = K.playerFromDrop(K.wlDrop)
	if not p then
		return K.notify("pick a player first")
	end
	K.teleportToPlayer(p)
end)
K.TabPlayers:button("Spectate selected player", function()
	local p = K.playerFromDrop(K.wlDrop)
	if p and K.spectatePlayer(p) then
		K.notify("spectating " .. p.Name)
	else
		K.notify("pick a player first")
	end
end)
K.TabPlayers:section("Whitelist")
K.TabPlayers:button("Clear whitelist", function()
	K.Whitelist = {}
	K.commitWhitelist()
	K.notify("whitelist cleared")
end)
K.TabPlayers:toggle("wl_friends", "Also whitelist my Roblox friends", false)
K.TabPlayers:toggle("wl_hide", "Hide whitelisted players from ESP, chams and radar", true)
K.TabPlayers:section("Current whitelist")
K.WlLabel = K.TabPlayers:note("", 44)
K.WlLabel.TextTruncate = Enum.TextTruncate.AtEnd
K.WlLabel.TextYAlignment = Enum.TextYAlignment.Top
K.register("wl_ids", "", function(v)
	if type(v) ~= "string" then
		return false
	end
	K.Whitelist = K.parseWhitelist(v)
	Cfg.wl_ids = K.formatWhitelist(K.Whitelist)
	K.refreshWhitelistLabel()
	return true
end)

K.TabMisc:section("Spectate")
K.specDrop = K.TabMisc:dropdown(nil, "Player", K.initialNames, K.initialNames[1])
function K.refreshPlayerLists()
	local names = K.otherPlayerNames()
	K.specDrop:setOptions(names, true)
	K.wlDrop:setOptions(names, true)
end
K.TabMisc:button("Spectate selected player", function()
	local p = K.playerFromDrop(K.specDrop)
	if p and K.spectatePlayer(p) then
		K.notify("spectating " .. p.Name)
	else
		K.notify("pick a player first")
	end
end)
K.TabMisc:button("Spectate next player", function()
	local opts = K.specDrop.options
	if #opts == 0 then
		return K.notify("no other players")
	end
	local idx = table.find(opts, K.specDrop.value) or 0
	K.specDrop:set(opts[idx % #opts + 1])
	local p = K.playerFromDrop(K.specDrop)
	if p and K.spectatePlayer(p) then
		K.notify("spectating " .. p.Name)
	end
end)
K.TabMisc:button("Stop spectating", function()
	if K.Spectating then
		K.stopSpectate()
		K.notify("stopped spectating")
	else
		K.notify("not spectating")
	end
end)
K.TabMisc:note("Aimbot, soft aim, triggerbot, recoil compensation and fly pause while you spectate. Pick a name from the Player list.", 44)
K.track(K.Players.PlayerAdded:Connect(function()
	task.defer(K.refreshPlayerLists)
end))
K.track(K.Players.PlayerRemoving:Connect(function(plr)
	if K.Spectating == plr then
		K.stopSpectate()
	end
	K.FriendCache[plr.UserId] = nil
	task.defer(K.refreshPlayerLists)
end))

-- Session: anti-AFK, rejoin, server hop
function K.rejoin()
	local ok, err = pcall(function()
		if #K.Players:GetPlayers() <= 1 then
			K.TeleportService:Teleport(game.PlaceId, K.LocalPlayer)
		else
			K.TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, K.LocalPlayer)
		end
	end)
	K.notify(ok and "rejoining..." or ("rejoin failed: " .. tostring(err)))
end

function K.httpGetBody(url)
	if K.HttpRequest then
		local ok, res = pcall(K.HttpRequest, { Url = url, Method = "GET" })
		if ok and type(res) == "table" and (res.Success or res.StatusCode == 200) and type(res.Body) == "string" then
			return res.Body
		end
	end
	if K.HAS_HTTPGET then
		local ok, body = pcall(function()
			return game:HttpGet(url)
		end)
		if ok and type(body) == "string" then
			return body
		end
	end
	return nil
end

function K.serverHop()
	if not K.HAS_HTTP then
		return K.notify("no HTTP function on this executor: server hop is disabled")
	end
	K.notify("looking for another server...")
	task.spawn(function()
		local url = "https://games.roblox.com/v1/games/" .. tostring(game.PlaceId)
			.. "/servers/Public?sortOrder=Asc&limit=100&excludeFullGames=true"
		local body = K.httpGetBody(url)
		local ok, data = pcall(function()
			return K.HttpService:JSONDecode(body)
		end)
		if not ok or type(data) ~= "table" or type(data.data) ~= "table" then
			return K.notify("server list unavailable")
		end
		local pool = {}
		for _, s in ipairs(data.data) do
			if type(s) == "table" and type(s.id) == "string" and s.id ~= game.JobId
				and K.isFiniteNumber(s.playing) and K.isFiniteNumber(s.maxPlayers) and s.playing < s.maxPlayers then
				table.insert(pool, s.id)
			end
		end
		if #pool == 0 then
			return K.notify("no other open server found")
		end
		local tpOk, err = pcall(function()
			K.TeleportService:TeleportToPlaceInstance(game.PlaceId, pool[math.random(#pool)], K.LocalPlayer)
		end)
		K.notify(tpOk and "hopping..." or ("hop failed: " .. tostring(err)))
	end)
end

K.TabMisc:section("Session")
K.TabMisc:toggle("misc_afk", "Anti-AFK", false)
K.TabMisc:note(K.VirtualUser and "Sends a tiny input when the game reports you idle." or "VirtualUser is not available here: Anti-AFK does nothing.", 30)
K.TabMisc:button("Rejoin this server", K.rejoin)
K.TabMisc:button("Server hop", K.serverHop)
K.TabMisc:note(K.HAS_HTTP and "Server hop picks a random open public server from the first 100 the list returns." or "No HTTP function detected: server hop is disabled.", 30)

if K.VirtualUser then
	K.track(K.LocalPlayer.Idled:Connect(function()
		if not Cfg.misc_afk then
			return
		end
		pcall(function()
			K.VirtualUser:CaptureController()
			K.VirtualUser:ClickButton2(Vector2.new())
		end)
	end))
end

---------------------------------------------------------------------------------------------
-- Mouse emission (integer pixels, sub-pixel remainder carried)
---------------------------------------------------------------------------------------------
K.mouseAccum = Vector2.zero
K.recoilAccum = Vector2.zero -- separate, so aim code resetting its own remainder cannot eat recoil pixels
K.LastSent = Vector2.zero
function K.trunc(n)
	return n >= 0 and math.floor(n) or math.ceil(n)
end
-- sends the whole-pixel part of acc, returns the remainder
function K.sendWhole(acc)
	local ix, iy = K.trunc(acc.X), K.trunc(acc.Y)
	if ix ~= 0 or iy ~= 0 then
		mousemoverel(ix, iy)
		K.LastSent += Vector2.new(ix, iy)
		return acc - Vector2.new(ix, iy)
	end
	return acc
end
function K.emitMouse(delta)
	K.mouseAccum = K.sendWhole(K.mouseAccum + delta)
end
function K.emitRecoil(delta)
	K.recoilAccum = K.sendWhole(K.recoilAccum + delta)
end
function K.resetMouseAccum()
	K.mouseAccum = Vector2.zero
end

K.lastMouseLoc = nil
function K.consumeUserDelta()
	local raw
	if K.UIS.MouseBehavior == Enum.MouseBehavior.LockCenter then
		raw = K.UIS:GetMouseDelta()
		K.lastMouseLoc = nil
	else
		local m = K.UIS:GetMouseLocation()
		raw = K.lastMouseLoc and (m - K.lastMouseLoc) or Vector2.zero
		K.lastMouseLoc = m
	end
	local user = raw - K.LastSent
	K.LastSent = Vector2.zero
	return user
end

---------------------------------------------------------------------------------------------
-- Drawing objects
---------------------------------------------------------------------------------------------
K.drawings = {} -- every Drawing object, for cleanup
function K.newDrawing(kind, props)
	local d = Drawing.new(kind)
	for k, v in pairs(props) do
		d[k] = v
	end
	table.insert(K.drawings, d)
	return d
end
function K.removeDrawing(d)
	pcall(function()
		d:Remove()
	end)
end

K.FovAim, K.FovSoft, K.Snap = nil, nil, nil
if K.HAS_DRAWING then
	K.FovAim = K.newDrawing("Circle", { NumSides = 64, Thickness = 1, Filled = false, Visible = false })
	K.FovSoft = K.newDrawing("Circle", { NumSides = 64, Thickness = 1, Filled = false, Visible = false })
	K.Snap = K.newDrawing("Line", { Thickness = 1, Visible = false })
end

-- crosshair: four arms (each with a black outline line behind it) and an optional centre dot
K.Cross = nil
if K.HAS_DRAWING then
	K.Cross = {
		arms = {},
		outlines = {},
		dotOutline = K.newDrawing("Circle", { NumSides = 12, Filled = true, Color = Color3.new(0, 0, 0), Radius = 2.5, Visible = false, ZIndex = 10 }),
		dot = K.newDrawing("Circle", { NumSides = 12, Filled = true, Radius = 1.5, Visible = false, ZIndex = 11 }),
	}
	for i = 1, 4 do
		K.Cross.outlines[i] = K.newDrawing("Line", { Thickness = 3, Color = Color3.new(0, 0, 0), Visible = false, ZIndex = 10 })
		K.Cross.arms[i] = K.newDrawing("Line", { Thickness = 1, Visible = false, ZIndex = 11 })
	end
end

function K.drawFov(ctx)
	if not K.HAS_DRAWING then
		return
	end
	local showA = Cfg.aim_enabled and Cfg.aim_showfov
	K.FovAim.Visible = showA
	if showA then
		K.FovAim.Position = ctx.cursor
		K.FovAim.Radius = Cfg.aim_fov
		K.FovAim.Color = Cfg.aim_fovcolor
	end
	local showS = Cfg.soft_enabled and Cfg.soft_showfov
	K.FovSoft.Visible = showS
	if showS then
		K.FovSoft.Position = ctx.cursor
		K.FovSoft.Radius = Cfg.soft_fov
		K.FovSoft.Color = Cfg.soft_fovcolor
	end
end

function K.drawSnapline(ctx)
	local show = Cfg.esp_snapline and Target.player ~= nil and Target.screen ~= nil
	K.Snap.Visible = show
	if show then
		K.Snap.From = ctx.cursor
		K.Snap.To = Target.screen
		K.Snap.Color = Cfg.esp_snapcolor
	end
end

K.CROSS_DIRS = { Vector2.new(0, -1), Vector2.new(0, 1), Vector2.new(-1, 0), Vector2.new(1, 0) }
K.crossWasShown = false
function K.hideCross()
	for i = 1, 4 do
		K.Cross.arms[i].Visible = false
		K.Cross.outlines[i].Visible = false
	end
	K.Cross.dot.Visible = false
	K.Cross.dotOutline.Visible = false
	K.crossWasShown = false
end

function K.runCrosshair(ctx)
	if not K.Cross then
		return
	end
	if not Cfg.ch_on then
		if K.crossWasShown then
			K.hideCross()
		end
		return
	end
	K.crossWasShown = true
	local center = ctx.viewport / 2
	local gap, len, thick = Cfg.ch_gap, Cfg.ch_len, Cfg.ch_thick
	for i, d in ipairs(K.CROSS_DIRS) do
		local a, b = center + d * gap, center + d * (gap + len)
		local arm = K.Cross.arms[i]
		arm.From = a
		arm.To = b
		arm.Color = Cfg.ch_color
		arm.Thickness = thick
		arm.Visible = true
		local ol = K.Cross.outlines[i]
		ol.From = a - d
		ol.To = b + d
		ol.Thickness = thick + 2
		ol.Visible = Cfg.ch_outline
	end
	K.Cross.dot.Position = center
	K.Cross.dot.Radius = 1 + thick * 0.5
	K.Cross.dot.Color = Cfg.ch_color
	K.Cross.dot.Visible = Cfg.ch_dot
	K.Cross.dotOutline.Position = center
	K.Cross.dotOutline.Radius = 2 + thick * 0.5
	K.Cross.dotOutline.Visible = Cfg.ch_dot and Cfg.ch_outline
end

---------------------------------------------------------------------------------------------
-- Aimbot / Soft aim / Triggerbot / Recoil
---------------------------------------------------------------------------------------------
K.aimLock = nil

function K.applyCameraAim(ctx, targetPos, factor)
	local cam = ctx.cam
	cam.CFrame = cam.CFrame:Lerp(CFrame.lookAt(cam.CFrame.Position, targetPos), K.clamp(factor, 0, 1))
end

function K.runAimbot(ctx, dt)
	if not Cfg.aim_enabled or K.Main.Visible or not K.bindActive(Cfg.aim_mode, Cfg.aim_key) then
		K.aimLock = nil
		table.clear(K.HeadRoll)
		return false
	end
	local t = K.selectTarget({
		fov = Cfg.aim_fov, part = Cfg.aim_part, team = Cfg.tgt_team, wall = Cfg.tgt_wall,
		maxStuds = Cfg.tgt_maxdist, predict = Cfg.pred_on, switch = Cfg.aim_partswitch,
		priority = Cfg.aim_priority,
	}, ctx, K.aimLock)
	if not t then
		K.aimLock = nil
		K.resetMouseAccum()
		return false
	end
	Target.player, Target.screen = t.player, t.screen
	K.aimLock = Cfg.aim_sticky and t.player or nil
	local f = K.smoothFactor(Cfg.aim_smooth, dt)
	if Cfg.aim_method == "Mouse" and K.HAS_MOUSEMOVE then
		K.emitMouse((t.screen - ctx.cursor) * f * Cfg.aim_mousescale)
	else
		K.applyCameraAim(ctx, t.pos, f)
	end
	return true
end

function K.runSoftAim(ctx, dt, userDelta)
	if not Cfg.soft_enabled or K.Main.Visible or not K.bindActive(Cfg.soft_mode, Cfg.soft_key) then
		K.resetMouseAccum()
		return
	end
	local t = K.selectTarget({
		fov = Cfg.soft_fov, part = Cfg.soft_part, team = Cfg.tgt_team, wall = Cfg.tgt_wall,
		maxStuds = Cfg.tgt_maxdist, predict = Cfg.soft_predict,
	}, ctx, nil)
	if not t then
		return
	end
	Target.player, Target.screen = t.player, t.screen
	local toTarget = t.screen - ctx.cursor
	local step = K.softAssist(userDelta, toTarget, Cfg.soft_strength, Cfg.soft_maxstep,
		Cfg.soft_deadzone, Cfg.soft_minmove, Cfg.soft_toward)
	if step.Magnitude <= 0 then
		return
	end
	local j = Cfg.soft_jitter
	if j > 0 then
		step += Vector2.new((math.random() * 2 - 1) * j, (math.random() * 2 - 1) * j)
	end
	if K.HAS_MOUSEMOVE then
		K.emitMouse(step * Cfg.aim_mousescale)
	else
		-- no mousemoverel: nudge the camera by the same fraction of the way to the target
		K.applyCameraAim(ctx, t.pos, step.Magnitude / math.max(toTarget.Magnitude, 1))
	end
end

-- triggerbot: fires once an enemy has been under the cursor for the configured delay
K.trigSince, K.trigLast = nil, 0

function K.playerFromInstance(inst)
	local m = inst
	while m and m ~= workspace do
		if m:IsA("Model") and m:FindFirstChildOfClass("Humanoid") then
			return K.Players:GetPlayerFromCharacter(m), m
		end
		m = m.Parent
	end
	return nil, nil
end

function K.runTrigger(ctx)
	if not Cfg.trig_enabled or not K.HAS_CLICK or K.Main.Visible or not K.bindActive(Cfg.trig_mode, Cfg.trig_key) then
		K.trigSince = nil
		return
	end
	local ray = ctx.cam:ViewportPointToRay(ctx.cursor.X, ctx.cursor.Y)
	local inst = K.castThrough(ctx, ray.Origin, ray.Direction * Cfg.tgt_maxdist, nil)
	local valid = false
	if inst then
		local plr, model = K.playerFromInstance(inst)
		if plr and plr ~= K.LocalPlayer and not K.isWhitelisted(plr) and not (Cfg.tgt_team and K.sameTeam(plr))
			and not (Cfg.tgt_ff and model:FindFirstChildOfClass("ForceField")) then
			local hum = model:FindFirstChildOfClass("Humanoid")
			valid = hum ~= nil and hum.Health > 0 and (inst.Position - ctx.origin).Magnitude <= Cfg.tgt_maxdist
		end
	end
	if not valid then
		K.trigSince = nil
		return
	end
	local now = os.clock()
	K.trigSince = K.trigSince or now
	if now - K.trigSince >= Cfg.trig_delay / 1000 and now - K.trigLast >= Cfg.trig_interval / 1000 then
		K.trigLast = now
		mouse1click()
	end
end

-- recoil compensation: pulls the view down while the fire key is held, released on key up, focus loss or spectate
K.recoilSince, K.recoilPulled = nil, 0
function K.runRecoil(dt)
	local active = Cfg.rc_enabled and K.HAS_MOUSEMOVE and not K.Main.Visible and not K.Spectating
		and K.isBindDown(Cfg.rc_key)
	if not active then
		K.recoilSince, K.recoilPulled = nil, 0
		K.recoilAccum = Vector2.zero
		return
	end
	local now = os.clock()
	K.recoilSince = K.recoilSince or now
	local px = K.recoilStep(now - K.recoilSince, Cfg.rc_delay / 1000, Cfg.rc_strength, dt, K.recoilPulled, Cfg.rc_max)
	if px > 0 then
		K.recoilPulled += px
		K.emitRecoil(Vector2.new(0, px))
	end
end

---------------------------------------------------------------------------------------------
-- ESP
---------------------------------------------------------------------------------------------
K.ESP = {} -- plr -> drawing set
K.ESP_SINGLE = { "name", "tool", "dist", "hpBack", "hpFill", "tracer", "boxFill", "box", "headdot" }

function K.createESP(plr)
	if not K.HAS_DRAWING or plr == K.LocalPlayer or K.ESP[plr] then
		return
	end
	local o = {
		name = K.newDrawing("Text", { Center = true, Outline = true, Size = 13, Visible = false }),
		tool = K.newDrawing("Text", { Center = true, Outline = true, Size = 13, Visible = false }),
		dist = K.newDrawing("Text", { Center = true, Outline = true, Size = 13, Visible = false }),
		hpBack = K.newDrawing("Square", { Filled = true, Color = Color3.new(0, 0, 0), Transparency = 0.6, Visible = false }),
		hpFill = K.newDrawing("Square", { Filled = true, Visible = false }),
		tracer = K.newDrawing("Line", { Thickness = 1, Visible = false }),
		boxFill = K.newDrawing("Square", { Filled = true, Visible = false, ZIndex = 1 }),
		box = K.newDrawing("Square", { Filled = false, Thickness = 1, Visible = false, ZIndex = 2 }),
		headdot = K.newDrawing("Circle", { NumSides = 16, Filled = true, Radius = 3, Visible = false, ZIndex = 3 }),
		arrow = K.HAS_TRIANGLE and K.newDrawing("Triangle", { Filled = true, Visible = false, ZIndex = 3 }) or nil,
		corners = {},
		bones = {},
	}
	for i = 1, 8 do
		o.corners[i] = K.newDrawing("Line", { Thickness = 1, Visible = false, ZIndex = 2 })
	end
	for i = 1, K.MAX_BONES do
		o.bones[i] = K.newDrawing("Line", { Thickness = 1, Visible = false })
	end
	K.ESP[plr] = o
end

function K.eachBodyDrawing(o, fn)
	for _, k in ipairs(K.ESP_SINGLE) do
		fn(o[k])
	end
	for _, l in ipairs(o.corners) do
		fn(l)
	end
	for _, l in ipairs(o.bones) do
		fn(l)
	end
end

function K.hideDrawing(d)
	d.Visible = false
end

-- everything except the off-screen arrow
function K.hideBody(o)
	K.eachBodyDrawing(o, K.hideDrawing)
end

function K.hideESP(o)
	K.hideBody(o)
	if o.arrow then
		o.arrow.Visible = false
	end
end

function K.destroyESP(plr)
	local o = K.ESP[plr]
	if not o then
		return
	end
	K.ESP[plr] = nil
	K.eachBodyDrawing(o, K.removeDrawing)
	if o.arrow then
		K.removeDrawing(o.arrow)
	end
end

function K.teamColorOf(plr)
	local t = plr.Team
	return t and t.TeamColor.Color or plr.TeamColor.Color
end

function K.espColorFor(plr, visible)
	local color
	if Cfg.esp_visonly then
		color = visible and Cfg.esp_viscolor or Cfg.esp_hidcolor
	elseif Cfg.esp_colormode == "Team" then
		color = K.teamColorOf(plr)
	elseif Cfg.esp_colormode == "Rainbow" then
		color = Color3.fromHSV((os.clock() * 0.25) % 1, 1, 1)
	else
		color = Cfg.esp_color
	end
	if Cfg.esp_hltarget and Target.player == plr then
		color = Cfg.esp_targetcolor
	end
	return color
end

function K.heldToolName(char)
	local tool = char:FindFirstChildOfClass("Tool")
	return tool and tool.Name or nil
end

function K.updateESP(plr, o, ctx)
	local char = plr.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not hum or not root or hum.Health <= 0 or not K.isPlausibleVec(root.Position) then
		return K.hideESP(o)
	end
	if (Cfg.esp_team and K.sameTeam(plr)) or (Cfg.wl_hide and K.isWhitelisted(plr)) then
		return K.hideESP(o)
	end
	local studs = (root.Position - ctx.origin).Magnitude
	if studs > Cfg.esp_maxdist then
		return K.hideESP(o)
	end

	local cam = ctx.cam
	local cf, size = char:GetBoundingBox()
	local half = Vector3.new(0, size.Y / 2, 0)
	local top = cam:WorldToViewportPoint(cf.Position + half)
	local bot = cam:WorldToViewportPoint(cf.Position - half)
	local front = top.Z > 0 and bot.Z > 0
	local rootScreen, rootOn = cam:WorldToViewportPoint(root.Position)
	local wantArrow = o.arrow ~= nil and Cfg.esp_arrows and not rootOn
	if not front and not wantArrow then
		return K.hideESP(o)
	end

	local visible = true
	if Cfg.esp_visonly then
		local head = char:FindFirstChild("Head") or root
		visible = K.hasLineOfSight(ctx, head.Position, char)
	end
	local color, ts = K.espColorFor(plr, visible), Cfg.esp_textsize
	local alpha = Cfg.esp_fade and K.fadeAlpha(studs, Cfg.esp_maxdist, Cfg.esp_fademin) or 1

	-- off-screen arrow on a ring around the screen centre
	if o.arrow then
		o.arrow.Visible = wantArrow
		if wantArrow then
			local center = ctx.viewport / 2
			local dir
			if rootScreen.Z > 0 then
				dir = Vector2.new(rootScreen.X, rootScreen.Y) - center
			else
				local rel = cam.CFrame:PointToObjectSpace(root.Position)
				dir = Vector2.new(rel.X, rel.Z)
			end
			local radius = math.max(math.min(Cfg.esp_arrowradius, math.min(ctx.viewport.X, ctx.viewport.Y) / 2 - Cfg.esp_arrowsize), 10)
			local pa, pb, pc = K.arrowPoints(center, dir, radius, Cfg.esp_arrowsize)
			o.arrow.PointA = pa
			o.arrow.PointB = pb
			o.arrow.PointC = pc
			o.arrow.Color = color
			o.arrow.Transparency = alpha
		end
	end
	if not front then
		return K.hideBody(o)
	end

	local height = math.abs(bot.Y - top.Y)
	local width = height * 0.5
	local cx = (top.X + bot.X) / 2
	local topY = math.min(top.Y, bot.Y)
	local botY = math.max(top.Y, bot.Y)
	local left = cx - width / 2

	-- box (full outline or corner brackets) and optional fill
	local fullBox = Cfg.esp_box and Cfg.esp_boxstyle == "Full"
	o.box.Visible = fullBox
	if fullBox then
		o.box.Position = Vector2.new(left, topY)
		o.box.Size = Vector2.new(width, height)
		o.box.Color = color
		o.box.Transparency = alpha
	end
	local showFill = Cfg.esp_box and Cfg.esp_boxfill
	o.boxFill.Visible = showFill
	if showFill then
		o.boxFill.Position = Vector2.new(left, topY)
		o.boxFill.Size = Vector2.new(width, height)
		o.boxFill.Color = color
		o.boxFill.Transparency = Cfg.esp_boxfillalpha * alpha
	end
	if Cfg.esp_box and Cfg.esp_boxstyle == "Corners" then
		local segs = K.cornerSegments(left, topY, width, height, math.max(height * 0.2, 4))
		for i = 1, 8 do
			local line = o.corners[i]
			line.From = segs[i][1]
			line.To = segs[i][2]
			line.Color = color
			line.Transparency = alpha
			line.Visible = true
		end
	else
		for _, l in ipairs(o.corners) do
			l.Visible = false
		end
	end

	-- name, with the held tool directly under it
	local toolName = Cfg.esp_tool and K.heldToolName(char) or nil
	o.tool.Visible = toolName ~= nil
	if toolName then
		o.tool.Text = toolName
		o.tool.Size = ts
		o.tool.Color = color
		o.tool.Transparency = alpha
		o.tool.Position = Vector2.new(cx, topY - ts - 3)
	end
	o.name.Visible = Cfg.esp_name
	if Cfg.esp_name then
		o.name.Text = Cfg.esp_namemode == "Username" and plr.Name or plr.DisplayName
		o.name.Size = ts
		o.name.Color = color
		o.name.Transparency = alpha
		o.name.Position = Vector2.new(cx, topY - ts - 3 - (toolName and ts + 1 or 0))
	end

	o.dist.Visible = Cfg.esp_dist
	if Cfg.esp_dist then
		o.dist.Text = string.format("%d studs", math.floor(studs + 0.5))
		o.dist.Size = ts
		o.dist.Color = color
		o.dist.Transparency = alpha
		o.dist.Position = Vector2.new(cx, botY + 2)
	end

	local showHp = Cfg.esp_health and hum.MaxHealth > 0
	o.hpBack.Visible = showHp
	o.hpFill.Visible = showHp
	if showHp then
		local hp = K.clamp(hum.Health / hum.MaxHealth, 0, 1)
		o.hpBack.Position = Vector2.new(left - 7, topY - 1)
		o.hpBack.Size = Vector2.new(4, height + 2)
		o.hpBack.Transparency = 0.6 * alpha
		o.hpFill.Position = Vector2.new(left - 6, topY + height * (1 - hp))
		o.hpFill.Size = Vector2.new(2, height * hp)
		o.hpFill.Color = Color3.fromHSV(hp * 0.33, 1, 1)
		o.hpFill.Transparency = alpha
	end

	if Cfg.esp_skeleton then
		local bones = hum.RigType == Enum.HumanoidRigType.R15 and K.R15_BONES or K.R6_BONES
		for i = 1, K.MAX_BONES do
			local line, pair = o.bones[i], bones[i]
			local shown = false
			if pair then
				local pa, pb = char:FindFirstChild(pair[1]), char:FindFirstChild(pair[2])
				if pa and pb then
					local a = cam:WorldToViewportPoint(pa.Position)
					local b = cam:WorldToViewportPoint(pb.Position)
					if a.Z > 0 and b.Z > 0 then
						line.From = Vector2.new(a.X, a.Y)
						line.To = Vector2.new(b.X, b.Y)
						line.Color = color
						line.Transparency = alpha
						shown = true
					end
				end
			end
			line.Visible = shown
		end
	else
		for _, l in ipairs(o.bones) do
			l.Visible = false
		end
	end

	local showDot = false
	if Cfg.esp_headdot then
		local head = char:FindFirstChild("Head")
		if head and head:IsA("BasePart") then
			local hp = cam:WorldToViewportPoint(head.Position)
			if hp.Z > 0 then
				o.headdot.Position = Vector2.new(hp.X, hp.Y)
				o.headdot.Radius = Cfg.esp_headsize
				o.headdot.Color = color
				o.headdot.Transparency = alpha
				showDot = true
			end
		end
	end
	o.headdot.Visible = showDot

	o.tracer.Visible = Cfg.esp_tracers
	if Cfg.esp_tracers then
		local origin
		if Cfg.esp_tracerorigin == "Center" then
			origin = ctx.viewport / 2
		elseif Cfg.esp_tracerorigin == "Mouse" then
			origin = K.UIS:GetMouseLocation()
		else
			origin = Vector2.new(ctx.viewport.X / 2, ctx.viewport.Y)
		end
		o.tracer.From = origin
		o.tracer.To = Vector2.new(cx, botY)
		o.tracer.Color = color
		o.tracer.Transparency = alpha
	end
end

K.espWasHidden = false
function K.runESP(ctx)
	if not Cfg.esp_enabled then
		if not K.espWasHidden then
			for _, o in pairs(K.ESP) do
				K.hideESP(o)
			end
			K.espWasHidden = true
		end
		return
	end
	K.espWasHidden = false
	for plr, o in pairs(K.ESP) do
		if plr.Parent then
			K.updateESP(plr, o, ctx)
		else
			K.hideESP(o)
		end
	end
end

---------------------------------------------------------------------------------------------
-- Radar (Drawing): top-down minimap, centred on you, up = camera forward
---------------------------------------------------------------------------------------------
K.Radar = nil
if K.HAS_DRAWING then
	K.Radar = {
		back = K.newDrawing("Square", { Filled = true, Color = Color3.fromRGB(10, 10, 16), Transparency = 0.55, Visible = false, ZIndex = 1 }),
		border = K.newDrawing("Square", { Filled = false, Thickness = 1, Visible = false, ZIndex = 2 }),
		lineH = K.newDrawing("Line", { Thickness = 1, Transparency = 0.25, Visible = false, ZIndex = 2 }),
		lineV = K.newDrawing("Line", { Thickness = 1, Transparency = 0.25, Visible = false, ZIndex = 2 }),
		me = K.newDrawing("Circle", { NumSides = 12, Radius = 3, Filled = true, Color = Color3.new(1, 1, 1), Visible = false, ZIndex = 3 }),
		dots = {}, -- plr -> Circle, created on first use
	}
end

function K.destroyRadarDot(plr)
	if K.Radar and K.Radar.dots[plr] then
		K.removeDrawing(K.Radar.dots[plr])
		K.Radar.dots[plr] = nil
	end
end

K.radarWasShown = false
function K.hideRadar()
	K.Radar.back.Visible = false
	K.Radar.border.Visible = false
	K.Radar.lineH.Visible = false
	K.Radar.lineV.Visible = false
	K.Radar.me.Visible = false
	for _, d in pairs(K.Radar.dots) do
		d.Visible = false
	end
	K.radarWasShown = false
end

function K.runRadar(ctx)
	if not K.Radar then
		return
	end
	if not Cfg.radar_on then
		if K.radarWasShown then
			K.hideRadar()
		end
		return
	end
	K.radarWasShown = true
	local size = Cfg.radar_size
	local half = size / 2
	local origin = K.cornerOrigin(Cfg.radar_pos, ctx.viewport, size, size, 12, 40)
	local center = origin + Vector2.new(half, half)

	K.Radar.back.Position = origin
	K.Radar.back.Size = Vector2.new(size, size)
	K.Radar.back.Visible = true
	K.Radar.border.Position = origin
	K.Radar.border.Size = Vector2.new(size, size)
	K.Radar.border.Color = Cfg.accent
	K.Radar.border.Visible = true
	K.Radar.lineH.From = Vector2.new(origin.X, center.Y)
	K.Radar.lineH.To = Vector2.new(origin.X + size, center.Y)
	K.Radar.lineH.Color = Cfg.accent
	K.Radar.lineH.Visible = true
	K.Radar.lineV.From = Vector2.new(center.X, origin.Y)
	K.Radar.lineV.To = Vector2.new(center.X, origin.Y + size)
	K.Radar.lineV.Color = Cfg.accent
	K.Radar.lineV.Visible = true
	K.Radar.me.Position = center
	K.Radar.me.Visible = true

	local look = ctx.cam.CFrame.LookVector
	for _, plr in ipairs(K.Players:GetPlayers()) do
		if plr ~= K.LocalPlayer then
			local char = plr.Character
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			local root = char and char:FindFirstChild("HumanoidRootPart")
			local valid = hum ~= nil and root ~= nil and hum.Health > 0 and K.isPlausibleVec(root.Position)
				and not (Cfg.esp_team and K.sameTeam(plr))
				and not (Cfg.wl_hide and K.isWhitelisted(plr))
			local dot = K.Radar.dots[plr]
			if not valid then
				if dot then
					dot.Visible = false
				end
			else
				if not dot then
					dot = K.newDrawing("Circle", { NumSides = 12, Radius = 3, Filled = true, Visible = false, ZIndex = 3 })
					K.Radar.dots[plr] = dot
				end
				local off, pinned = K.radarOffset(root.Position - ctx.origin, look, Cfg.radar_range, half - 5)
				dot.Position = center + off
				if Cfg.esp_hltarget and Target.player == plr then
					dot.Color = Cfg.esp_targetcolor
				elseif Cfg.radar_teamcolors then
					dot.Color = K.teamColorOf(plr)
				else
					dot.Color = Cfg.radar_color
				end
				dot.Transparency = pinned and 0.45 or 1
				dot.Visible = true
			end
		end
	end
end

---------------------------------------------------------------------------------------------
-- Chams (Highlight instances, one per player, parented under the menu's ScreenGui)
---------------------------------------------------------------------------------------------
K.Chams = {} -- plr -> Highlight

function K.destroyCham(plr)
	local h = K.Chams[plr]
	if h then
		K.Chams[plr] = nil
		pcall(function()
			h:Destroy()
		end)
	end
end

function K.runChams(ctx)
	if not Cfg.chams_on then
		for plr in pairs(K.Chams) do
			K.destroyCham(plr)
		end
		return
	end
	for _, plr in ipairs(K.Players:GetPlayers()) do
		if plr ~= K.LocalPlayer then
			local char = plr.Character
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			local root = char and char:FindFirstChild("HumanoidRootPart")
			local want = hum ~= nil and root ~= nil and hum.Health > 0 and K.isPlausibleVec(root.Position)
				and not (Cfg.esp_team and K.sameTeam(plr))
				and not (Cfg.wl_hide and K.isWhitelisted(plr))
				and (root.Position - ctx.origin).Magnitude <= Cfg.esp_maxdist
			if not want then
				K.destroyCham(plr)
			else
				local h = K.Chams[plr]
				if not h or not h.Parent then
					h = K.new("Highlight", { Parent = K.Gui })
					K.Chams[plr] = h
				end
				if h.Adornee ~= char then
					h.Adornee = char
				end
				local fill, outline
				if Cfg.chams_follow then
					local visible = true
					if Cfg.esp_visonly then
						visible = K.hasLineOfSight(ctx, (char:FindFirstChild("Head") or root).Position, char)
					end
					fill = K.espColorFor(plr, visible)
					outline = fill
				else
					fill, outline = Cfg.chams_fill, Cfg.chams_outline
				end
				h.FillColor = fill
				h.OutlineColor = outline
				h.FillTransparency = 1 - Cfg.chams_fillalpha
				h.OutlineTransparency = 1 - Cfg.chams_outlinealpha
				h.DepthMode = Cfg.chams_depth == "Occluded" and Enum.HighlightDepthMode.Occluded
					or Enum.HighlightDepthMode.AlwaysOnTop
			end
		end
	end
	for plr in pairs(K.Chams) do
		if plr.Parent ~= K.Players then
			K.destroyCham(plr)
		end
	end
end

if K.HAS_DRAWING then
	for _, plr in ipairs(K.Players:GetPlayers()) do
		K.createESP(plr)
	end
	K.track(K.Players.PlayerAdded:Connect(K.createESP))
end
K.track(K.Players.PlayerRemoving:Connect(function(plr)
	K.destroyESP(plr)
	K.destroyRadarDot(plr)
	K.destroyCham(plr)
	K.Vel[plr] = nil
	K.HeadRoll[plr] = nil
	if K.aimLock == plr then
		K.aimLock = nil
	end
end))

---------------------------------------------------------------------------------------------
-- Misc: walkspeed / jump power / infinite jump / fly / noclip / camera FOV / world / click teleport
---------------------------------------------------------------------------------------------
K.orig = setmetatable({}, { __mode = "k" }) -- humanoid -> {ws, jp, ujp}

function K.restoreMisc(hum, o)
	if o.ws ~= nil then
		hum.WalkSpeed = o.ws
		o.ws = nil
	end
	if o.jp ~= nil then
		hum.JumpPower = o.jp
		hum.UseJumpPower = o.ujp
		o.jp, o.ujp = nil, nil
	end
end

function K.runMisc()
	local char = K.LocalPlayer.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hum then
		return
	end
	local o = K.orig[hum]
	if not o then
		o = {}
		K.orig[hum] = o
	end
	if Cfg.misc_ws_on then
		if o.ws == nil then
			o.ws = hum.WalkSpeed
		end
		hum.WalkSpeed = Cfg.misc_ws
	elseif o.ws ~= nil then
		hum.WalkSpeed = o.ws
		o.ws = nil
	end
	if Cfg.misc_jp_on then
		if o.jp == nil then
			o.jp, o.ujp = hum.JumpPower, hum.UseJumpPower
		end
		hum.UseJumpPower = true
		hum.JumpPower = Cfg.misc_jp
	elseif o.jp ~= nil then
		hum.JumpPower = o.jp
		hum.UseJumpPower = o.ujp
		o.jp, o.ujp = nil, nil
	end
end

K.track(K.UIS.JumpRequest:Connect(function()
	if not Cfg.misc_infjump then
		return
	end
	local hum = K.playerHumanoid(K.LocalPlayer)
	if hum then
		hum:ChangeState(Enum.HumanoidStateType.Jumping)
	end
end))

K.flyWasOn = false
function K.runFly(dt)
	local char = K.LocalPlayer.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not Cfg.fly_on then
		if K.flyWasOn then
			K.flyWasOn = false
			if root then
				root.AssemblyLinearVelocity = Vector3.zero
			end
		end
		return
	end
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local cam = workspace.CurrentCamera
	if not hum or not root or hum.Health <= 0 or not cam or K.Spectating then
		return
	end
	K.flyWasOn = true
	local dir = Vector3.zero
	if not K.UIS:GetFocusedTextBox() then
		local cf = cam.CFrame
		if K.UIS:IsKeyDown(Enum.KeyCode.W) then dir += cf.LookVector end
		if K.UIS:IsKeyDown(Enum.KeyCode.S) then dir -= cf.LookVector end
		if K.UIS:IsKeyDown(Enum.KeyCode.D) then dir += cf.RightVector end
		if K.UIS:IsKeyDown(Enum.KeyCode.A) then dir -= cf.RightVector end
		if K.UIS:IsKeyDown(Enum.KeyCode.Space) then dir += Vector3.yAxis end
		if K.UIS:IsKeyDown(Enum.KeyCode.LeftControl) then dir -= Vector3.yAxis end
	end
	root.AssemblyLinearVelocity = Vector3.zero
	if dir.Magnitude > 0 then
		root.CFrame += dir.Unit * Cfg.fly_speed * dt
	end
end

K.noclipTouched = setmetatable({}, { __mode = "k" }) -- parts whose CanCollide we turned off
function K.restoreNoclip()
	for p in pairs(K.noclipTouched) do
		if p.Parent then
			p.CanCollide = true
		end
	end
	table.clear(K.noclipTouched)
end
function K.runNoclip()
	if not Cfg.noclip_on then
		if next(K.noclipTouched) ~= nil then
			K.restoreNoclip()
		end
		return
	end
	local char = K.LocalPlayer.Character
	if not char then
		return
	end
	for _, p in ipairs(char:GetDescendants()) do
		if p:IsA("BasePart") and p.CanCollide then
			K.noclipTouched[p] = true
			p.CanCollide = false
		end
	end
end

-- camera FOV override: remembers the game's value per camera and puts it back when turned off
K.FovState = { cam = nil, orig = nil }
function K.restoreFov()
	if K.FovState.cam and K.FovState.cam.Parent and K.FovState.orig then
		K.FovState.cam.FieldOfView = K.FovState.orig
	end
	K.FovState.cam, K.FovState.orig = nil, nil
end
function K.runCameraFov(cam)
	if Cfg.misc_fov_on then
		if K.FovState.cam ~= cam then
			K.restoreFov()
			K.FovState.cam, K.FovState.orig = cam, cam.FieldOfView
		end
		cam.FieldOfView = Cfg.misc_fov
	elseif K.FovState.cam then
		K.restoreFov()
	end
end

-- world overrides (fullbright, no fog): feature -> instance -> property -> the game's own value
K.Overrides = {}
function K.applyOverride(feature, inst, prop, value)
	local feat = K.Overrides[feature]
	if not feat then
		feat = {}
		K.Overrides[feature] = feat
	end
	local saved = feat[inst]
	if not saved then
		saved = {}
		feat[inst] = saved
	end
	if saved[prop] == nil then
		saved[prop] = inst[prop]
	end
	if inst[prop] ~= value then
		inst[prop] = value
	end
end
function K.restoreOverrides(feature)
	local feat = K.Overrides[feature]
	if not feat then
		return
	end
	K.Overrides[feature] = nil
	for inst, saved in pairs(feat) do
		if inst.Parent then
			for prop, v in pairs(saved) do
				pcall(function()
					inst[prop] = v
				end)
			end
		end
	end
end
function K.runWorld()
	if Cfg.world_fullbright then
		for prop, v in pairs(K.FULLBRIGHT) do
			K.applyOverride("fullbright", K.Lighting, prop, v)
		end
	else
		K.restoreOverrides("fullbright")
	end
	if Cfg.world_nofog then
		for prop, v in pairs(K.NOFOG) do
			K.applyOverride("nofog", K.Lighting, prop, v)
		end
		for _, c in ipairs(K.Lighting:GetChildren()) do
			if c:IsA("Atmosphere") then
				K.applyOverride("nofog", c, "Density", 0)
				K.applyOverride("nofog", c, "Haze", 0)
			end
		end
	else
		K.restoreOverrides("nofog")
	end
end

-- click teleport: hold the teleport key and click the world
function K.clickTeleport()
	local char = K.LocalPlayer.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	local hum = K.playerHumanoid(K.LocalPlayer)
	local cam = workspace.CurrentCamera
	if not root or not hum or hum.Health <= 0 or not cam or K.Spectating then
		return
	end
	local m = K.UIS:GetMouseLocation()
	local ray = cam:ViewportPointToRay(m.X, m.Y)
	K.RayParams.FilterDescendantsInstances = { char, cam }
	local hit = workspace:Raycast(ray.Origin, ray.Direction * K.TP_MAX_RANGE, K.RayParams)
	if not hit or not K.isPlausibleVec(hit.Position) then
		return K.notify("click teleport: nothing to land on")
	end
	local lift = math.max(hum.HipHeight + root.Size.Y / 2, 3) + 0.5
	root.CFrame = CFrame.new(hit.Position + Vector3.new(0, lift, 0)) * (root.CFrame - root.CFrame.Position)
	root.AssemblyLinearVelocity = Vector3.zero
end

---------------------------------------------------------------------------------------------
-- Status HUD
---------------------------------------------------------------------------------------------
K.HudRows = {}
do
	local function holdOrAlways(mode, key)
		return mode == "Always" and "always" or K.shortBind(key)
	end
	local defs = {
		{ "Aimbot", function() return Cfg.aim_enabled, holdOrAlways(Cfg.aim_mode, Cfg.aim_key) end },
		{ "Soft aim", function() return Cfg.soft_enabled, holdOrAlways(Cfg.soft_mode, Cfg.soft_key) end },
		{ "Triggerbot", function() return Cfg.trig_enabled and K.HAS_CLICK, holdOrAlways(Cfg.trig_mode, Cfg.trig_key) end },
		{ "Recoil", function() return Cfg.rc_enabled and K.HAS_MOUSEMOVE, K.shortBind(Cfg.rc_key) end },
		{ "ESP", function() return Cfg.esp_enabled and K.HAS_DRAWING end },
		{ "Chams", function() return Cfg.chams_on end },
		{ "Radar", function() return Cfg.radar_on and K.HAS_DRAWING end },
		{ "Fly", function() return Cfg.fly_on end },
		{ "Noclip", function() return Cfg.noclip_on end },
		{ "Click TP", function() return Cfg.tp_on, K.shortBind(Cfg.tp_key) end },
		{ "Spectate", function() return K.Spectating ~= nil, K.Spectating and K.Spectating.Name or nil end },
	}
	for i, def in ipairs(defs) do
		local f = K.new("Frame", { Size = UDim2.new(1, 0, 0, 16), BackgroundTransparency = 1, LayoutOrder = i, Parent = K.HUD })
		local nameL = K.new("TextLabel", {
			Size = UDim2.fromOffset(70, 16),
			BackgroundTransparency = 1,
			Text = def[1],
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			Parent = f,
		})
		local stateL = K.new("TextLabel", {
			Size = UDim2.new(1, -70, 1, 0),
			Position = UDim2.fromOffset(70, 0),
			BackgroundTransparency = 1,
			RichText = true,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Right,
			Parent = f,
		})
		table.insert(K.HudRows, { frame = f, name = nameL, state = stateL, get = def[2] })
	end
end

function K.refreshHud()
	if not Cfg.hud_on then
		return
	end
	local accent, dim = K.hex(Cfg.accent), K.hex(K.C.dim)
	for _, r in ipairs(K.HudRows) do
		local on, detail = r.get()
		on = on == true
		r.frame.Visible = on or not Cfg.hud_onlyon
		r.name.TextColor3 = on and K.C.text or K.C.dim
		local text = ('<font color="%s">%s</font>'):format(on and accent or dim, on and "ON" or "OFF")
		if detail then
			text = ('<font color="%s">%s</font>  '):format(dim, tostring(detail):sub(1, 14)) .. text
		end
		r.state.Text = text
	end
end

---------------------------------------------------------------------------------------------
-- Main loops
---------------------------------------------------------------------------------------------
-- target info panel: name, health bar, distance and held tool of the locked target
function K.runTargetInfo(ctx)
	local plr = Target.player
	local char = plr and plr.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not Cfg.tinfo_on or not hum or not root then
		K.InfoPanel.Visible = false
		return
	end
	local maxHp = hum.MaxHealth
	local hp = 0
	if not K.isFiniteNumber(maxHp) then
		hp = 1 -- some games use an infinite max health; show a full bar instead of failing
	elseif maxHp > 0 and K.isFiniteNumber(hum.Health) then
		hp = K.clamp(hum.Health / maxHp, 0, 1)
	end
	local function whole(n)
		return K.isFiniteNumber(n) and tostring(math.floor(n + 0.5)) or "inf"
	end
	K.InfoName.Text = plr.DisplayName ~= plr.Name and (plr.DisplayName .. " (@" .. plr.Name .. ")") or plr.Name
	K.InfoBarFill.Size = UDim2.fromScale(hp, 1)
	K.InfoBarFill.BackgroundColor3 = Color3.fromHSV(hp * 0.33, 1, 1)
	K.InfoLine.Text = string.format("HP %s/%s   -   %s studs",
		whole(hum.Health), whole(maxHp), whole((root.Position - ctx.origin).Magnitude))
	local tool = K.heldToolName(char)
	K.InfoTool.Visible = tool ~= nil
	K.InfoTool.Text = tool and ("Holding: " .. tool) or ""
	K.InfoPanel.Visible = true
end

-- FPS / ping readout, refreshed twice a second from the Heartbeat step
K.perfAcc, K.perfFrames = 0, 0
function K.runPerf(dt)
	K.perfFrames += 1
	K.perfAcc += dt
	if K.perfAcc < 0.5 then
		return
	end
	local fps = K.perfFrames / K.perfAcc
	K.perfFrames, K.perfAcc = 0, 0
	if not Cfg.perf_on then
		return
	end
	local ms = K.getPingSeconds() * 1000
	local parts = { string.format("FPS %d", math.floor(fps + 0.5)) }
	table.insert(parts, ms > 0 and string.format("Ping %d ms", math.floor(ms + 0.5)) or "Ping --")
	if Cfg.perf_clock then
		table.insert(parts, os.date("%H:%M"))
	end
	K.PerfLabel.Text = table.concat(parts, "   |   ")
end

K.errSeen = {}
function K.safe(tag, fn, ...)
	local ok, ret = pcall(fn, ...)
	if not ok then
		local key = tag .. tostring(ret)
		if not K.errSeen[key] then
			K.errSeen[key] = true
			warn(K.LOG .. tag .. ": " .. tostring(ret))
		end
		return nil
	end
	return ret
end

function K.onRender(dt)
	dt = math.min(dt, 0.1)
	local cam = workspace.CurrentCamera
	if not cam then
		return
	end
	K.safe("camera fov", K.runCameraFov, cam)
	K.safe("spectate", K.runSpectate)
	K.safe("velocity", K.trackVelocities, dt)
	local ctx = K.buildCtx(cam)
	local userDelta = K.consumeUserDelta()
	Target.player, Target.screen = nil, nil
	K.safe("fov", K.drawFov, ctx)
	if K.Spectating then
		K.aimLock, K.trigSince = nil, nil
		table.clear(K.HeadRoll)
		K.resetMouseAccum()
	else
		local aimed = K.safe("aimbot", K.runAimbot, ctx, dt)
		if not aimed then
			K.safe("softaim", K.runSoftAim, ctx, dt, userDelta)
		end
		K.safe("trigger", K.runTrigger, ctx)
	end
	K.safe("recoil", K.runRecoil, dt)
	K.safe("targetinfo", K.runTargetInfo, ctx)
	if K.HAS_DRAWING then
		K.safe("crosshair", K.runCrosshair, ctx)
		K.safe("snapline", K.drawSnapline, ctx)
		K.safe("esp", K.runESP, ctx)
		K.safe("radar", K.runRadar, ctx)
	end
	K.safe("chams", K.runChams, ctx)
end

K.hudAcc = 0
K.RunService:BindToRenderStep(K.RENDER_NAME, Enum.RenderPriority.Camera.Value + 1, K.onRender)
K.track(K.RunService.Heartbeat:Connect(function(dt)
	K.safe("misc", K.runMisc)
	K.safe("fly", K.runFly, dt)
	K.safe("world", K.runWorld)
	K.safe("perf", K.runPerf, dt)
	K.hudAcc += dt
	if K.hudAcc >= 0.2 then
		K.hudAcc = 0
		K.safe("hud", K.refreshHud)
	end
end))
K.track(K.RunService.Stepped:Connect(function()
	K.safe("noclip", K.runNoclip)
end))

-- feature hotkeys: { hotkey config id, toggle config id, name for the toast }
K.HOTKEYS = {
	{ "hk_aim", "aim_enabled", "Aimbot" },
	{ "hk_soft", "soft_enabled", "Soft aim" },
	{ "hk_trig", "trig_enabled", "Triggerbot" },
	{ "hk_rc", "rc_enabled", "Recoil compensation" },
	{ "hk_esp", "esp_enabled", "ESP" },
	{ "hk_chams", "chams_on", "Chams" },
	{ "hk_radar", "radar_on", "Radar" },
	{ "hk_ch", "ch_on", "Crosshair" },
	{ "hk_fly", "fly_on", "Fly" },
	{ "hk_noclip", "noclip_on", "Noclip" },
	{ "hk_fullbright", "world_fullbright", "Fullbright" },
	{ "hk_tp", "tp_on", "Click teleport" },
}

K.track(K.UIS.InputBegan:Connect(function(input, gameProcessed)
	if K.Listening then
		local name
		if input.UserInputType == Enum.UserInputType.Keyboard then
			name = (input.KeyCode == Enum.KeyCode.Escape) and "None" or input.KeyCode.Name
		elseif input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.MouseButton2
			or input.UserInputType == Enum.UserInputType.MouseButton3 then
			name = input.UserInputType.Name
		end
		if name then
			local l = K.Listening
			K.Listening = nil
			Setters[l.id](name)
		end
		return
	end
	if input.UserInputType == Enum.UserInputType.Keyboard and not K.UIS:GetFocusedTextBox()
		and Cfg.menu_key ~= "None" and input.KeyCode.Name == Cfg.menu_key then
		K.closePopup()
		K.Main.Visible = not K.Main.Visible
		return
	end
	if not gameProcessed and not K.UIS:GetFocusedTextBox() then
		local pressed
		if input.UserInputType == Enum.UserInputType.Keyboard then
			pressed = input.KeyCode.Name
		elseif input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.MouseButton2
			or input.UserInputType == Enum.UserInputType.MouseButton3 then
			pressed = input.UserInputType.Name
		end
		if pressed then
			for _, h in ipairs(K.HOTKEYS) do
				if Cfg[h[1]] == pressed then
					Setters[h[2]](not Cfg[h[2]])
					K.notify(h[3] .. (Cfg[h[2]] and " on" or " off"))
				end
			end
		end
	end
	if input.UserInputType == Enum.UserInputType.MouseButton1 and not gameProcessed
		and Cfg.tp_on and K.isBindDown(Cfg.tp_key) then
		K.safe("click teleport", K.clickTeleport)
	end
end))

---------------------------------------------------------------------------------------------
-- Unload (one cleanup path)
---------------------------------------------------------------------------------------------
function K.unload()
	if K.Unloaded then
		return
	end
	K.Unloaded = true
	pcall(function()
		K.RunService:UnbindFromRenderStep(K.RENDER_NAME)
	end)
	for _, c in ipairs(K.conns) do
		pcall(function()
			c:Disconnect()
		end)
	end
	pcall(K.closePopup)
	pcall(K.stopSpectate)
	pcall(K.restoreNoclip)
	pcall(K.restoreFov)
	pcall(K.restoreOverrides, "fullbright")
	pcall(K.restoreOverrides, "nofog")
	pcall(function()
		local root = K.LocalPlayer.Character and K.LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
		if K.flyWasOn and root then
			root.AssemblyLinearVelocity = Vector3.zero
		end
	end)
	for _, d in ipairs(K.drawings) do
		K.removeDrawing(d)
	end
	for hum, o in pairs(K.orig) do
		if hum.Parent then
			pcall(K.restoreMisc, hum, o)
		end
	end
	pcall(function()
		K.Gui:Destroy()
	end)
	if genv.WrenchUnload == K.unload then
		genv.WrenchUnload = nil
	end
end
genv.WrenchUnload = K.unload

K.TabSet:button("Unload Clauded", K.unload)

---------------------------------------------------------------------------------------------
-- Startup: this game's profile wins over the autoload config
---------------------------------------------------------------------------------------------
function K.startupLoad()
	if not K.HAS_FS then
		return
	end
	local ok, err = pcall(function()
		if isfile(K.PLACE_FILE) then
			local good, a, b = K.applyConfig(readfile(K.PLACE_FILE))
			if good then
				K.notify(("game profile loaded (%d applied, %d ignored)"):format(a, b))
			else
				K.notify("game profile unreadable: " .. tostring(a))
			end
			return
		end
		local name = K.readAutoloadName()
		if not name then
			return
		end
		local path = K.CONFIG_DIR .. "/" .. name .. ".json"
		if not isfile(path) then
			K.notify("autoload config missing: " .. name)
			return
		end
		local good, a, b = K.applyConfig(readfile(path))
		if good then
			K.notify(("autoloaded %s (%d applied, %d ignored)"):format(name, a, b))
		else
			K.notify("autoload config unreadable: " .. name)
		end
	end)
	if not ok then
		warn(K.LOG .. "startup load: " .. tostring(err))
	end
end

K.applyOpacity() -- the whole window exists now, so every surface gets covered
K.startupLoad()
K.safe("hud", K.refreshHud)

K.notify("Clauded loaded - press " .. Cfg.menu_key .. " to toggle the menu")
