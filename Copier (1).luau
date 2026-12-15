--[[
	FW Dex Explorer
	• Virtualized foldable tree — only visible rows exist, so 100k+ instances stay smooth
	• Click any row → instance dump (properties / attributes / tags / script source) + Copy
	• Search the whole game by name or class (sliced, never freezes)
	• Save Place → .rbxlx for Roblox Studio with a 1–100% progress bar

	Controls: left-click = select + dump + fold · arrow / right-click = fold only
	          RightShift = show / hide · drag title bars · drag the corner grips to resize
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")
local RunService = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
	Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
	LocalPlayer = Players.LocalPlayer
end

local CFG = {
	GuiName = "FWDexExplorer",
	Title = "FW Explorer",
	Width = 440,
	Height = 620,
	MinWidth = 360,
	MinHeight = 340,
	TitleH = 36,
	RowH = 22,
	Indent = 14,
	Font = Enum.Font.Code,
	UiFont = Enum.Font.Gotham,
	UiFontBold = Enum.Font.GothamBold,
	TextSize = 13,
	ToggleKey = Enum.KeyCode.RightShift,

	MaxRows = 200000,         -- bound on the flattened tree
	MaxFilterResults = 2000,  -- bound on search hits
	FilterDebounce = 0.25,    -- seconds after the last keystroke
	SliceSeconds = 0.006,     -- max search work per frame
	MaxView = 60000,          -- chars shown in the viewer (Copy always copies the full dump)

	Bg = Color3.fromRGB(17, 18, 24),
	Panel = Color3.fromRGB(24, 25, 33),
	Panel2 = Color3.fromRGB(32, 33, 45),
	RowHover = Color3.fromRGB(38, 40, 55),
	RowSel = Color3.fromRGB(44, 72, 135),
	Text = Color3.fromRGB(226, 228, 236),
	Dim = Color3.fromRGB(128, 132, 150),
	DimHex = "808496", -- same colour as Dim, for RichText
	Accent = Color3.fromRGB(96, 140, 255),
	Border = Color3.fromRGB(46, 48, 62),
	SaveGreen = Color3.fromRGB(50, 140, 80),
	Danger = Color3.fromRGB(190, 70, 70),

	ScriptColor = Color3.fromRGB(120, 200, 120),
	FolderColor = Color3.fromRGB(224, 192, 100),
	ModelColor = Color3.fromRGB(214, 160, 90),
	ServiceColor = Color3.fromRGB(150, 175, 255),
	PartColor = Color3.fromRGB(120, 180, 220),
	GuiColor = Color3.fromRGB(190, 140, 230),
	ValueColor = Color3.fromRGB(160, 210, 200),
	RemoteColor = Color3.fromRGB(240, 130, 110),
}

local ROOTS = {
	"Workspace", "Players", "Lighting", "ReplicatedFirst", "ReplicatedStorage",
	"StarterGui", "StarterPack", "StarterPlayer", "Teams", "SoundService", "Chat",
	"TextChatService", "MaterialService", "HttpService", "TweenService", "RunService",
	"UserInputService", "CoreGui",
}

-- ─── helpers ──────────────────────────────────────────────
local conns = {}
local function track(c)
	conns[#conns + 1] = c
	return c
end

local function new(class, props, parent)
	local inst = Instance.new(class)
	for k, v in pairs(props) do
		inst[k] = v
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end

local function corner(inst, radius)
	return new("UICorner", { CornerRadius = UDim.new(0, radius) }, inst)
end

local function stroke(inst, color, thickness)
	return new("UIStroke", { Color = color, Thickness = thickness or 1 }, inst)
end

local function guiContainers()
	local list = {}
	if typeof(gethui) == "function" then
		local ok, h = pcall(gethui)
		if ok and h then
			list[#list + 1] = h
		end
	end
	list[#list + 1] = CoreGui
	local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if pg then
		list[#list + 1] = pg
	end
	return list
end

-- re-running the script replaces the old window instead of stacking a second one
local function destroyOld()
	for _, container in ipairs(guiContainers()) do
		local ok, old = pcall(container.FindFirstChild, container, CFG.GuiName)
		if ok and old then
			pcall(old.Destroy, old)
		end
	end
end

local function protect(gui)
	for _, container in ipairs(guiContainers()) do
		if pcall(function()
			gui.Parent = container
		end) and gui.Parent == container then
			return
		end
	end
	gui.Parent = LocalPlayer:WaitForChild("PlayerGui")
end

local function safeName(inst)
	local ok, n = pcall(function()
		return inst.Name
	end)
	if not ok then
		return "[invalid]"
	end
	if n == "" then
		return "[Unnamed]"
	end
	return n
end

local function isScript(inst)
	local ok, r = pcall(inst.IsA, inst, "LuaSourceContainer")
	return ok and r
end

local function setClip(text)
	local okEnv, env = pcall(getfenv)
	if not okEnv or type(env) ~= "table" then
		return false
	end
	for _, name in ipairs({ "setclipboard", "set_clipboard", "toclipboard" }) do
		local fn = env[name]
		if typeof(fn) == "function" and pcall(fn, text) then
			return true
		end
	end
	return false
end

local function getPath(inst)
	local parts = {}
	local cur = inst
	while cur and cur ~= game do
		table.insert(parts, 1, cur.Name)
		cur = cur.Parent
	end
	return "game." .. table.concat(parts, ".")
end

-- cut a string to at most n bytes without splitting a UTF-8 character
local function utf8Cut(s, n)
	if #s <= n then
		return s
	end
	local cut = n
	while cut > 0 do
		local b = s:byte(cut + 1)
		if b and b >= 0x80 and b < 0xC0 then
			cut = cut - 1
		else
			break
		end
	end
	return s:sub(1, cut)
end

local function escapeRich(s)
	s = s:gsub("&", "&amp;")
	s = s:gsub("<", "&lt;")
	s = s:gsub(">", "&gt;")
	s = s:gsub('"', "&quot;")
	s = s:gsub("'", "&apos;")
	return s
end

local function valueToString(v)
	local t = typeof(v)
	if t == "string" then
		return string.format("%q", v)
	elseif t == "number" or t == "boolean" then
		return tostring(v)
	elseif t == "Instance" then
		return v:GetFullName()
	elseif t == "Vector3" then
		return string.format("Vector3.new(%.4g, %.4g, %.4g)", v.X, v.Y, v.Z)
	elseif t == "Vector2" then
		return string.format("Vector2.new(%.4g, %.4g)", v.X, v.Y)
	elseif t == "CFrame" then
		local x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22 = v:GetComponents()
		return string.format(
			"CFrame.new(%.4g, %.4g, %.4g, %.4g, %.4g, %.4g, %.4g, %.4g, %.4g, %.4g, %.4g, %.4g)",
			x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22
		)
	elseif t == "Color3" then
		return string.format("Color3.fromRGB(%d, %d, %d)", math.floor(v.R * 255 + 0.5), math.floor(v.G * 255 + 0.5), math.floor(v.B * 255 + 0.5))
	elseif t == "UDim2" then
		return string.format("UDim2.new(%s, %s, %s, %s)", tostring(v.X.Scale), tostring(v.X.Offset), tostring(v.Y.Scale), tostring(v.Y.Offset))
	elseif t == "UDim" then
		return string.format("UDim.new(%s, %s)", tostring(v.Scale), tostring(v.Offset))
	elseif t == "EnumItem" then
		return tostring(v)
	elseif t == "BrickColor" then
		return string.format("BrickColor.new(%q)", v.Name)
	elseif t == "NumberSequence" or t == "ColorSequence" or t == "NumberRange" or t == "Rect" or t == "Region3" then
		return tostring(v)
	elseif t == "nil" then
		return "nil"
	else
		local ok, s = pcall(tostring, v)
		return ok and s or ("<" .. t .. ">")
	end
end

-- common properties to probe (safe list — avoids hang on huge/protected props)
local PROP_LIST = {
	"Name", "ClassName", "Parent", "Archivable",
	"Transparency", "Reflectance", "Material", "Color", "BrickColor", "Size", "Position", "CFrame", "Anchored", "CanCollide", "CanTouch", "CanQuery", "Massless", "CastShadow",
	"Text", "TextColor3", "TextSize", "Font", "FontFace", "TextScaled", "TextWrapped", "TextXAlignment", "TextYAlignment", "RichText",
	"BackgroundColor3", "BackgroundTransparency", "BorderSizePixel", "BorderColor3", "Image", "ImageColor3", "ImageTransparency", "ScaleType",
	"Visible", "ZIndex", "LayoutOrder", "SizeConstraint", "ClipsDescendants", "Active", "Selectable",
	"Enabled", "Value", "MaxValue", "MinValue",
	"SoundId", "Volume", "PlaybackSpeed", "Looped", "Playing", "TimePosition",
	"Texture", "TextureID", "MeshId", "MeshId",
	"Health", "MaxHealth", "WalkSpeed", "JumpPower", "JumpHeight", "HipHeight",
	"CameraType", "FieldOfView", "CameraSubject",
	"PrimaryPart", "WorldPivot",
	"Source", -- scripts
	"RunContext",
	"Disabled",
}

local function dumpInstance(inst)
	local lines = {}
	table.insert(lines, "-- " .. inst.ClassName .. " · " .. safeName(inst))
	table.insert(lines, "-- Path: " .. getPath(inst))
	table.insert(lines, "-- FullName: " .. inst:GetFullName())
	table.insert(lines, "")

	-- children summary
	local kids = inst:GetChildren()
	table.insert(lines, "-- Children (" .. #kids .. "):")
	if #kids == 0 then
		table.insert(lines, "--   (none)")
	else
		for i = 1, math.min(#kids, 40) do
			local c = kids[i]
			table.insert(lines, string.format("--   [%d] %s (%s)", i, safeName(c), c.ClassName))
		end
		if #kids > 40 then
			table.insert(lines, "--   ... +" .. (#kids - 40) .. " more")
		end
	end
	table.insert(lines, "")

	-- attributes
	local attrs = inst:GetAttributes()
	local attrKeys = {}
	for k in pairs(attrs) do
		table.insert(attrKeys, k)
	end
	table.sort(attrKeys)
	table.insert(lines, "-- Attributes (" .. #attrKeys .. "):")
	if #attrKeys == 0 then
		table.insert(lines, "--   (none)")
	else
		for _, k in ipairs(attrKeys) do
			table.insert(lines, string.format("--   %s = %s", k, valueToString(attrs[k])))
		end
	end
	table.insert(lines, "")

	-- tags
	local okTags, tags = pcall(function()
		return game:GetService("CollectionService"):GetTags(inst)
	end)
	if okTags and tags and #tags > 0 then
		table.insert(lines, "-- Tags: " .. table.concat(tags, ", "))
		table.insert(lines, "")
	end

	-- properties
	table.insert(lines, "-- Properties:")
	local seen = {}
	for _, prop in ipairs(PROP_LIST) do
		if not seen[prop] then
			seen[prop] = true
			local ok, val = pcall(function()
				return inst[prop]
			end)
			if ok and val ~= nil then
				-- skip Parent Instance dump spam for Parent (already in path)
				if prop == "Parent" and typeof(val) == "Instance" then
					table.insert(lines, string.format("%s = %s", prop, val:GetFullName()))
				elseif prop == "Source" and type(val) == "string" and #val > 0 then
					-- handled below for scripts
				else
					table.insert(lines, string.format("%s = %s", prop, valueToString(val)))
				end
			end
		end
	end
	table.insert(lines, "")

	-- script source
	if isScript(inst) then
		table.insert(lines, "-- ─── Script Source ───")
		local src = nil

		if typeof(decompile) == "function" then
			local ok, result = pcall(decompile, inst)
			if ok and type(result) == "string" and #result > 0 then
				src = result
				table.insert(lines, "-- via decompile()")
			end
		end

		if not src then
			local ok, s = pcall(function()
				return inst.Source
			end)
			if ok and type(s) == "string" and #s > 0 then
				src = s
				table.insert(lines, "-- via .Source")
			end
		end

		if not src and typeof(getscriptbytecode) == "function" then
			local ok, bc = pcall(getscriptbytecode, inst)
			if ok and type(bc) == "string" and #bc > 0 then
				src = "-- [bytecode only — no decompile on this executor]\n-- length: " .. #bc .. " bytes"
			end
		end

		if src then
			table.insert(lines, "")
			table.insert(lines, src)
		else
			table.insert(lines, "-- source unavailable (need decompile / Source access)")
		end
	end

	return table.concat(lines, "\n")
end

-- ─── UI ───────────────────────────────────────────────────
destroyOld()

local Gui = new("ScreenGui", {
	Name = CFG.GuiName,
	ResetOnSpawn = false,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	DisplayOrder = 999,
	IgnoreGuiInset = true,
})
protect(Gui)
Gui.Destroying:Connect(function()
	for _, c in ipairs(conns) do
		pcall(c.Disconnect, c)
	end
	table.clear(conns)
end)

local function isPointerDown(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end
local function isPointerMove(input)
	return input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch
end

local function makeButton(parent, text, size, position, color)
	local b = new("TextButton", {
		Size = size,
		Position = position,
		BackgroundColor3 = color,
		Text = text,
		Font = CFG.UiFontBold,
		TextSize = 12,
		TextColor3 = Color3.new(1, 1, 1),
		BorderSizePixel = 0,
		AutoButtonColor = false,
	}, parent)
	corner(b, 6)
	-- hover uses transparency so callers can still recolour the button freely
	b.MouseEnter:Connect(function()
		b.BackgroundTransparency = 0.18
	end)
	b.MouseLeave:Connect(function()
		b.BackgroundTransparency = 0
	end)
	return b
end

local function makeDraggable(bar, frame)
	local dragging, dragStart, startPos = false, nil, nil
	bar.InputBegan:Connect(function(input)
		if isPointerDown(input) then
			dragging = true
			dragStart = input.Position
			startPos = frame.Position
			local c
			c = input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					dragging = false
					c:Disconnect()
				end
			end)
		end
	end)
	track(UserInputService.InputChanged:Connect(function(input)
		if dragging and isPointerMove(input) then
			local d = input.Position - dragStart
			frame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end))
end

local function makeGrip(parent)
	local grip = new("Frame", {
		Size = UDim2.fromOffset(16, 16),
		Position = UDim2.new(1, -16, 1, -16),
		BackgroundTransparency = 1,
		Active = true,
		ZIndex = 10,
	}, parent)
	for _, p in ipairs({ { 10, 10 }, { 6, 10 }, { 10, 6 } }) do
		local dot = new("Frame", {
			Size = UDim2.fromOffset(2, 2),
			Position = UDim2.fromOffset(p[1], p[2]),
			BackgroundColor3 = CFG.Dim,
			BorderSizePixel = 0,
			ZIndex = 10,
		}, grip)
		corner(dot, 1)
	end
	return grip
end

local function makeResizable(grip, frame, minW, minH)
	local resizing, startPos, startSize = false, nil, nil
	grip.InputBegan:Connect(function(input)
		if isPointerDown(input) then
			resizing = true
			startPos = input.Position
			startSize = frame.AbsoluteSize
			local c
			c = input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					resizing = false
					c:Disconnect()
				end
			end)
		end
	end)
	track(UserInputService.InputChanged:Connect(function(input)
		if resizing and isPointerMove(input) then
			local d = input.Position - startPos
			frame.Size = UDim2.fromOffset(math.max(minW, startSize.X + d.X), math.max(minH, startSize.Y + d.Y))
		end
	end))
end

-- main window --------------------------------------------------
local Main = new("Frame", {
	Name = "Main",
	Size = UDim2.fromOffset(CFG.Width, CFG.Height),
	Position = UDim2.new(0.5, -CFG.Width / 2 - 140, 0.5, -CFG.Height / 2),
	BackgroundColor3 = CFG.Bg,
	BorderSizePixel = 0,
	ClipsDescendants = true,
	Active = true,
}, Gui)
corner(Main, 10)
stroke(Main, CFG.Border)

local TitleBar = new("Frame", {
	Name = "TitleBar",
	Size = UDim2.new(1, 0, 0, CFG.TitleH),
	BackgroundColor3 = CFG.Panel,
	BorderSizePixel = 0,
}, Main)

local Logo = new("TextLabel", {
	Size = UDim2.fromOffset(24, 24),
	Position = UDim2.fromOffset(10, 6),
	BackgroundColor3 = CFG.Accent,
	Text = "FW",
	Font = CFG.UiFontBold,
	TextSize = 11,
	TextColor3 = Color3.new(1, 1, 1),
	BorderSizePixel = 0,
}, TitleBar)
corner(Logo, 6)

new("TextLabel", {
	Size = UDim2.new(1, -130, 0, 18),
	Position = UDim2.fromOffset(42, 3),
	BackgroundTransparency = 1,
	Font = CFG.UiFontBold,
	TextSize = 14,
	TextColor3 = CFG.Text,
	TextXAlignment = Enum.TextXAlignment.Left,
	Text = CFG.Title,
}, TitleBar)

new("TextLabel", {
	Size = UDim2.new(1, -130, 0, 13),
	Position = UDim2.fromOffset(42, 20),
	BackgroundTransparency = 1,
	Font = CFG.UiFont,
	TextSize = 11,
	TextColor3 = CFG.Dim,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextTruncate = Enum.TextTruncate.AtEnd,
	Text = "PlaceId " .. tostring(game.PlaceId) .. "  ·  " .. tostring(CFG.ToggleKey.Name) .. " hides",
}, TitleBar)

local CollapseBtn = makeButton(TitleBar, "–", UDim2.fromOffset(24, 24), UDim2.new(1, -62, 0, 6), CFG.Panel2)
local CloseBtn = makeButton(TitleBar, "×", UDim2.fromOffset(24, 24), UDim2.new(1, -32, 0, 6), CFG.Danger)
CloseBtn.TextSize = 16

local Body = new("Frame", {
	Name = "Body",
	Size = UDim2.new(1, 0, 1, -CFG.TitleH),
	Position = UDim2.fromOffset(0, CFG.TitleH),
	BackgroundTransparency = 1,
}, Main)

local SearchBox = new("TextBox", {
	Name = "Search",
	Size = UDim2.new(1, -88, 0, 28),
	Position = UDim2.fromOffset(8, 8),
	BackgroundColor3 = CFG.Panel,
	BorderSizePixel = 0,
	Font = CFG.Font,
	TextSize = CFG.TextSize,
	TextColor3 = CFG.Text,
	PlaceholderText = "search whole game — name or class",
	PlaceholderColor3 = CFG.Dim,
	ClearTextOnFocus = false,
	TextXAlignment = Enum.TextXAlignment.Left,
	Text = "",
}, Body)
corner(SearchBox, 6)
stroke(SearchBox, CFG.Border)
new("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 28) }, SearchBox)

local ClearBtn = new("TextButton", {
	Size = UDim2.fromOffset(22, 22),
	Position = UDim2.new(1, -25, 0, 3),
	BackgroundTransparency = 1,
	Text = "×",
	Font = CFG.UiFontBold,
	TextSize = 16,
	TextColor3 = CFG.Dim,
	Visible = false,
	ZIndex = 2,
}, SearchBox)

local RefreshBtn = makeButton(Body, "Refresh", UDim2.fromOffset(64, 28), UDim2.new(1, -72, 0, 8), CFG.Panel2)

local TreeScroll = new("ScrollingFrame", {
	Name = "Tree",
	Size = UDim2.new(1, -16, 1, -116),
	Position = UDim2.fromOffset(8, 44),
	BackgroundColor3 = CFG.Panel,
	BorderSizePixel = 0,
	ScrollBarThickness = 6,
	ScrollBarImageColor3 = CFG.Accent,
	CanvasSize = UDim2.fromOffset(0, 0),
	ScrollingDirection = Enum.ScrollingDirection.Y,
	ClipsDescendants = true,
}, Body)
corner(TreeScroll, 6)

local EmptyLabel = new("TextLabel", {
	Size = UDim2.new(1, -16, 0, 40),
	Position = UDim2.new(0, 8, 0.5, -20),
	BackgroundTransparency = 1,
	Font = CFG.UiFont,
	TextSize = 13,
	TextColor3 = CFG.Dim,
	Text = "nothing to show",
	Visible = false,
}, Body)
EmptyLabel.ZIndex = 5

-- bottom bar: progress + status + Save Place
local Bottom = new("Frame", {
	Name = "Bottom",
	Size = UDim2.new(1, 0, 0, 64),
	Position = UDim2.new(0, 0, 1, -64),
	BackgroundColor3 = CFG.Panel,
	BorderSizePixel = 0,
}, Body)
new("Frame", { Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = CFG.Border, BorderSizePixel = 0 }, Bottom)

local SaveBtn = makeButton(Bottom, "Save Place", UDim2.fromOffset(108, 28), UDim2.new(1, -116, 0, 8), CFG.SaveGreen)
SaveBtn.Name = "SavePlace"

local BarTrack = new("Frame", {
	Name = "ProgressTrack",
	Size = UDim2.new(1, -140, 0, 16),
	Position = UDim2.fromOffset(8, 14),
	BackgroundColor3 = CFG.Bg,
	BorderSizePixel = 0,
	ClipsDescendants = true,
}, Bottom)
corner(BarTrack, 8)
stroke(BarTrack, CFG.Border)

local BarFill = new("Frame", {
	Name = "Fill",
	Size = UDim2.new(0, 0, 1, 0),
	BackgroundColor3 = CFG.Accent,
	BorderSizePixel = 0,
}, BarTrack)
corner(BarFill, 8)

local BarLabel = new("TextLabel", {
	Name = "Pct",
	Size = UDim2.new(1, 0, 1, 0),
	BackgroundTransparency = 1,
	Font = CFG.UiFontBold,
	TextSize = 10,
	TextColor3 = Color3.new(1, 1, 1),
	Text = "",
	ZIndex = 2,
}, BarTrack)

local Status = new("TextLabel", {
	Size = UDim2.new(1, -28, 0, 20),
	Position = UDim2.fromOffset(8, 38),
	BackgroundTransparency = 1,
	Font = CFG.Font,
	TextSize = 12,
	TextColor3 = CFG.Dim,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextTruncate = Enum.TextTruncate.AtEnd,
	Text = "ready",
}, Bottom)

-- copy check: second bar + live log (shown while / after a save)
local ItemsGroup = new("Frame", {
	Name = "CopyCheck",
	Size = UDim2.new(1, 0, 0, 104),
	Position = UDim2.fromOffset(0, 62),
	BackgroundTransparency = 1,
	Visible = false,
}, Bottom)

local ItemsTrack = new("Frame", {
	Name = "CheckTrack",
	Size = UDim2.new(1, -92, 0, 16),
	Position = UDim2.fromOffset(8, 0),
	BackgroundColor3 = CFG.Bg,
	BorderSizePixel = 0,
	ClipsDescendants = true,
}, ItemsGroup)
corner(ItemsTrack, 8)
stroke(ItemsTrack, CFG.Border)

local function makeSegment(color)
	return new("Frame", {
		Size = UDim2.new(0, 0, 1, 0),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
	}, ItemsTrack)
end
local OkFill = makeSegment(Color3.fromRGB(50, 170, 90))
local WarnFill = makeSegment(Color3.fromRGB(200, 160, 50))
local BadFill = makeSegment(Color3.fromRGB(190, 70, 70))

local ItemsLabel = new("TextLabel", {
	Size = UDim2.new(1, 0, 1, 0),
	BackgroundTransparency = 1,
	Font = CFG.UiFontBold,
	TextSize = 10,
	TextColor3 = Color3.new(1, 1, 1),
	Text = "",
	ZIndex = 2,
}, ItemsTrack)

local ReportBtn = makeButton(ItemsGroup, "Report", UDim2.fromOffset(68, 22), UDim2.new(1, -76, 0, -3), CFG.Panel2)

local ItemsCur = new("TextLabel", {
	Size = UDim2.new(1, -16, 0, 14),
	Position = UDim2.fromOffset(8, 22),
	BackgroundTransparency = 1,
	Font = CFG.Font,
	TextSize = 11,
	TextColor3 = CFG.Text,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextTruncate = Enum.TextTruncate.AtEnd,
	RichText = true,
	Text = "",
}, ItemsGroup)

local LogLabel = new("TextLabel", {
	Size = UDim2.new(1, -16, 0, 60),
	Position = UDim2.fromOffset(8, 40),
	BackgroundTransparency = 1,
	Font = CFG.Font,
	TextSize = 11,
	TextColor3 = CFG.Dim,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextYAlignment = Enum.TextYAlignment.Top,
	TextWrapped = false,
	ClipsDescendants = true,
	RichText = true,
	Text = "",
}, ItemsGroup)

local BOTTOM_IDLE_H, BOTTOM_BUSY_H = 64, 166
local function setBottomBusy(busy)
	local h = busy and BOTTOM_BUSY_H or BOTTOM_IDLE_H
	ItemsGroup.Visible = busy
	Bottom.Size = UDim2.new(1, 0, 0, h)
	Bottom.Position = UDim2.new(0, 0, 1, -h)
	TreeScroll.Size = UDim2.new(1, -16, 1, -(44 + h + 8))
end

local MainGrip = makeGrip(Main)
makeResizable(MainGrip, Main, CFG.MinWidth, CFG.MinHeight)
makeDraggable(TitleBar, Main)

local collapsed, expandedHeight = false, CFG.Height
CollapseBtn.MouseButton1Click:Connect(function()
	collapsed = not collapsed
	Body.Visible = not collapsed
	MainGrip.Visible = not collapsed
	CollapseBtn.Text = collapsed and "+" or "–"
	if collapsed then
		expandedHeight = Main.AbsoluteSize.Y
		Main.Size = UDim2.fromOffset(Main.AbsoluteSize.X, CFG.TitleH)
	else
		Main.Size = UDim2.fromOffset(Main.AbsoluteSize.X, expandedHeight)
	end
end)
CloseBtn.MouseButton1Click:Connect(function()
	Gui:Destroy()
end)

track(UserInputService.InputBegan:Connect(function(input, processed)
	if not processed and input.KeyCode == CFG.ToggleKey then
		Gui.Enabled = not Gui.Enabled
	end
end))

-- viewer window ------------------------------------------------
local Viewer = new("Frame", {
	Name = "Viewer",
	Size = UDim2.fromOffset(540, 480),
	Position = UDim2.new(0.5, 0, 0.5, -240),
	BackgroundColor3 = CFG.Bg,
	BorderSizePixel = 0,
	Visible = false,
	ClipsDescendants = true,
	Active = true,
}, Gui)
corner(Viewer, 10)
stroke(Viewer, CFG.Border)

local VTitleBar = new("Frame", {
	Size = UDim2.new(1, 0, 0, CFG.TitleH),
	BackgroundColor3 = CFG.Panel,
	BorderSizePixel = 0,
}, Viewer)

local VBadge = new("TextLabel", {
	Size = UDim2.fromOffset(28, 20),
	Position = UDim2.fromOffset(10, 8),
	BackgroundColor3 = CFG.Dim,
	Text = "O",
	Font = CFG.UiFontBold,
	TextSize = 10,
	TextColor3 = CFG.Bg,
	BorderSizePixel = 0,
}, VTitleBar)
corner(VBadge, 5)

local VTitle = new("TextLabel", {
	Size = UDim2.new(1, -230, 0, 18),
	Position = UDim2.fromOffset(46, 3),
	BackgroundTransparency = 1,
	Font = CFG.UiFontBold,
	TextSize = 13,
	TextColor3 = CFG.Text,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextTruncate = Enum.TextTruncate.AtEnd,
	Text = "Instance",
}, VTitleBar)

local VSub = new("TextLabel", {
	Size = UDim2.new(1, -230, 0, 13),
	Position = UDim2.fromOffset(46, 20),
	BackgroundTransparency = 1,
	Font = CFG.Font,
	TextSize = 11,
	TextColor3 = CFG.Dim,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextTruncate = Enum.TextTruncate.AtEnd,
	Text = "",
}, VTitleBar)

local CopyBtn = makeButton(VTitleBar, "Copy", UDim2.fromOffset(56, 24), UDim2.new(1, -152, 0, 6), CFG.Accent)
local PathBtn = makeButton(VTitleBar, "Path", UDim2.fromOffset(52, 24), UDim2.new(1, -92, 0, 6), CFG.Panel2)
local VClose = makeButton(VTitleBar, "×", UDim2.fromOffset(24, 24), UDim2.new(1, -32, 0, 6), CFG.Danger)
VClose.TextSize = 16

local CodeScroll = new("ScrollingFrame", {
	Size = UDim2.new(1, -16, 1, -(CFG.TitleH + 16)),
	Position = UDim2.fromOffset(8, CFG.TitleH + 8),
	BackgroundColor3 = CFG.Panel,
	BorderSizePixel = 0,
	ScrollBarThickness = 6,
	ScrollBarImageColor3 = CFG.Accent,
	CanvasSize = UDim2.fromOffset(0, 0),
	AutomaticCanvasSize = Enum.AutomaticSize.XY,
}, Viewer)
corner(CodeScroll, 6)

local CodeBox = new("TextBox", {
	Size = UDim2.new(0, 0, 0, 0),
	AutomaticSize = Enum.AutomaticSize.XY,
	BackgroundTransparency = 1,
	Font = CFG.Font,
	TextSize = 13,
	TextColor3 = CFG.Text,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextYAlignment = Enum.TextYAlignment.Top,
	ClearTextOnFocus = false,
	MultiLine = true,
	TextEditable = false,
	Text = "",
}, CodeScroll)
new("UIPadding", {
	PaddingTop = UDim.new(0, 8),
	PaddingLeft = UDim.new(0, 10),
	PaddingRight = UDim.new(0, 10),
	PaddingBottom = UDim.new(0, 8),
}, CodeBox)

local ViewerGrip = makeGrip(Viewer)
makeResizable(ViewerGrip, Viewer, 360, 260)
makeDraggable(VTitleBar, Viewer)
VClose.MouseButton1Click:Connect(function()
	Viewer.Visible = false
end)

-- ─── Save Place (full game → .rbxlx for Roblox Studio) ────
-- Pipeline: load saver (1-5%) → scan (5-20%) → copy check (20-45%, second bar) → saver call
-- (45-99%, estimated) → verify file → 100%. The saver itself reports no progress, so 45-99% is an
-- ESTIMATE from a time curve (see SAVE.EstSecondsPerInstance); 100% is only set after it returns.
local SAVE = {
	-- Sources tried in order. All three come from the original file.
	-- Checked from my sandbox: #1 returned HTTP 404 (GitHub); #2 was not reachable from here
	-- (unverified); #3 is a thin loader that itself tries #1 then #2 and caches the saver.
	Urls = {
		"https://raw.githubusercontent.com/luau/UniversalSynSaveInstance/main/saveinstance.luau",
		"https://codeberg.org/phoriah/UniversalSynSaveInstance/raw/branch/main/saveinstance.luau",
		"https://raw.githubusercontent.com/rbxlx/UniversalSynSaveInstance/main/saveinstance.luau",
	},
	CachePath = "ussi_cache/saveinstance.luau", -- written by loader #3 (read from its source)
	MinSourceBytes = 100,
	MaxSourceBytes = 5 * 1024 * 1024,
	-- Saver integrity. "tofu" (default): pin the SHA-256 on first use, refuse a changed download later.
	-- "pinned": run only hashes listed in PinnedHashes. "off": legacy (sanity + compile only).
	SaverTrust = "tofu",
	PinnedHashes = {},           -- { { sha256 = "<64 hex>", version = "x.y" } } after YOU reviewed the code
	PinFile = "FW_SaverPins.txt",
	-- thin loaders that fetch and run MORE code: that payload cannot be verified here, so they are
	-- skipped unless AllowLoaders = true (url #3 below is one, per the earlier check of its source)
	LoaderUrls = { ["https://raw.githubusercontent.com/rbxlx/UniversalSynSaveInstance/main/saveinstance.luau"] = true },
	AllowLoaders = false,
	-- the copy check keeps running when the window is closed; true = closing the window CANCELS it
	-- explicitly (report marked INCOMPLETE, nothing saved)
	CancelOnClose = false,
	-- Is3dRenderingEnabled unreadable: false = leave rendering untouched, true = assume it was on
	AssumeRenderingEnabled = false,
	SliceSeconds = 0.006,        -- max scan work per frame before yielding (anti-lag)
	MaxInstances = 5000000,      -- hard bound on the scan loop
	DisableRendering = true,     -- turn 3D rendering off while saving; the ORIGINAL state is restored exactly
	UiInterval = 0.1,            -- UI refresh throttle (seconds)
	EstSecondsPerInstance = 0.004, -- UNCALIBRATED: only shapes the estimated bar, not the save
	EstMinTau = 15,
	Stage = { LoadEnd = 5, ScanEnd = 20, VerifyEnd = 45, WriteEstEnd = 99 },
	VerifyScripts = true,        -- decompile-check every script (slow on big places; false = skip)
	DecompileTimeout = 12,       -- seconds per script in the copy check
	VerifyWorkers = 3,           -- scripts checked in parallel
	MaxItems = 20000,            -- bound on checked items
	ReportGroupShow = 5,         -- groups up to this size are listed in full; bigger ones show a count + 3 examples
	LogLines = 4,                -- live log lines under the second bar
	Mark = { ok = "✓", warn = "!", bad = "✗" },
	CheckAssets = true,          -- ask ContentProvider whether each referenced asset loads (downloads unseen ones)
	MaxAssets = 3000,            -- unique assets checked
	AssetBatch = 25,             -- assets per PreloadAsync call
	AssetBatchTimeout = 15,      -- seconds before a batch counts as "no answer"
	AssetWorkers = 3,            -- batches in parallel
	MaxFailedAssetRecords = 2000,
	GeoSample = 150,             -- unions sampled for hidden-geometry readability
	MaxFidelityRecords = 3000,   -- non-default CollisionFidelity values recorded for the helper
	StageRuntimeGuis = true,     -- clone runtime-only UIs into StarterGui during the save, removed afterwards
	MaxStagedGuis = 100,
	-- PlayerGui children I believe Roblox creates itself (UNVERIFIED — edit as needed): never staged
	RuntimeGuiIgnore = { TouchGui = true, ProximityPrompts = true, BubbleChat = true, Chat = true, Freecam = true },
	-- options handed to the saver (FilePath is added per run). Semantics of the Isolate*/Remove* keys are
	-- from your original file; I could not fetch the saver source to verify them.
	SaverOptions = {
		mode = "full",
		ShowStatus = true,
		noscripts = false,
		timeout = 20,
		NilInstances = true,
		IsolateStarterPlayer = true,
		RemovePlayerCharacters = true,
	},
	MarkHex = { ok = "6CCF8A", warn = "E6B84A", bad = "E86A6A" },
	Green = Color3.fromRGB(50, 170, 90),
	Amber = Color3.fromRGB(200, 160, 50),
	Red = Color3.fromRGB(190, 70, 70),
}

local PROBE_GLOBALS = {
	"loadstring", "request", "http_request", "isfile", "readfile", "writefile",
	"makefolder", "getnilinstances", "decompile", "saveinstance", "savegame", "synsaveinstance",
}

local saveBusy = false
local barState = { pct = 0, lastUi = 0 }

-- ── rendering (#5): remember the ORIGINAL state, restore exactly that ──
local renderState = nil -- { original = bool, changed = bool } while a save has touched rendering

local function readRendering()
	local ok, v = pcall(RunService.Is3dRenderingEnabled, RunService)
	if ok and type(v) == "boolean" then
		return v
	end
	return nil
end

local function restoreRendering()
	local st = renderState
	renderState = nil
	if not st or not st.changed then
		return
	end
	pcall(RunService.Set3dRenderingEnabled, RunService, st.original)
	local now = readRendering()
	if now ~= nil and now ~= st.original then
		pcall(RunService.Set3dRenderingEnabled, RunService, st.original) -- one retry
		now = readRendering()
	end
	if now ~= nil and now ~= st.original then
		warn("[FW] 3D rendering could NOT be restored to its original state (" .. tostring(st.original) .. "); it is now " .. tostring(now))
	else
		print("[FW] 3D rendering restored to its original state (" .. tostring(st.original) .. ")")
	end
end

local function disableRenderingForSave()
	if not SAVE.DisableRendering then
		return
	end
	local original = readRendering()
	if original == nil then
		if SAVE.AssumeRenderingEnabled then
			original = true
		else
			print("[FW] 3D rendering: current state is unreadable (RunService:Is3dRenderingEnabled unavailable), so rendering is left untouched (SAVE.AssumeRenderingEnabled = true overrides)")
			return
		end
	end
	if original == false then
		renderState = { original = false, changed = false }
		print("[FW] 3D rendering is already off; leaving it as it is")
		return
	end
	if pcall(RunService.Set3dRenderingEnabled, RunService, false) then
		renderState = { original = original, changed = true }
		print("[FW] 3D rendering turned off for the save; will be restored to its original state (" .. tostring(original) .. ")")
	else
		warn("[FW] 3D rendering could not be turned off; continuing with it unchanged")
	end
end
Gui.Destroying:Connect(restoreRendering)

-- ── run control (#2): the analysis belongs to the RUN, not to the window ──
local activeRun = nil
local function newRun()
	return { cancelled = false, reason = nil }
end
local function cancelRun(run, reason)
	if run and not run.cancelled then
		run.cancelled = true
		run.reason = reason
	end
end
local function guiAlive()
	return Gui.Parent ~= nil
end
-- with the window closed the progress bars are gone, so milestones go to the console instead
local function runLog(text)
	if not guiAlive() then
		print("[FW] (window closed, run continues) " .. text)
	end
end
Gui.Destroying:Connect(function()
	if SAVE.CancelOnClose and activeRun then
		cancelRun(activeRun, "window closed (SAVE.CancelOnClose = true)")
	end
end)

local function setProgress(pct, text, color, force)
	pct = math.clamp(math.floor(pct), 1, 100)
	if pct < barState.pct then
		pct = barState.pct
	end
	barState.pct = pct
	local now = os.clock()
	if not force and now - barState.lastUi < SAVE.UiInterval then
		return
	end
	barState.lastUi = now
	if not Gui.Parent then
		return
	end
	BarFill.Size = UDim2.new(pct / 100, 0, 1, 0)
	BarLabel.Text = pct .. "%"
	if color then
		BarFill.BackgroundColor3 = color
	end
	if text then
		Status.Text = text
	end
end

local function reportCaps()
	local have, missing = {}, {}
	local okEnv, env = pcall(getfenv)
	if not okEnv or type(env) ~= "table" then
		print("[FW] could not read executor environment for the function report")
		return
	end
	for _, name in ipairs(PROBE_GLOBALS) do
		if typeof(env[name]) == "function" then
			table.insert(have, name)
		else
			table.insert(missing, name)
		end
	end
	print("[FW] executor functions present: " .. table.concat(have, ", "))
	print("[FW] executor functions missing: " .. table.concat(missing, ", "))
end

local function httpFetch(url)
	local ok, body = pcall(game.HttpGet, game, url, true)
	if ok and type(body) == "string" then
		return body
	end
	local req = (typeof(request) == "function" and request) or (typeof(http_request) == "function" and http_request)
	if req then
		local ok2, res = pcall(req, { Url = url, Method = "GET" })
		if ok2 and type(res) == "table" and type(res.Body) == "string" and (res.StatusCode == nil or res.StatusCode == 200) then
			return res.Body
		end
	end
	return nil
end

local function asCallable(v)
	if typeof(v) == "function" then
		return v
	end
	if type(v) == "table" then
		local mt = getmetatable(v)
		if type(mt) == "table" and typeof(mt.__call) == "function" then
			return function(...)
				return v(...)
			end
		end
	end
	return nil
end

-- ─── saver integrity (#7) ─────────────────────────────────
-- Downloaded code is checked BEFORE it is executed. What this can and cannot give you:
--   • sanity   : size bounds, not an HTML/error page, no NUL bytes, valid UTF-8, HTTPS source,
--                and it must compile. (Length alone is no longer trusted.)
--   • SHA-256  : the exact bytes are fingerprinted. The SAME bytes that were hashed are executed
--                (no second download), so there is no check-then-fetch gap.
--   • pinning  : SaverTrust = "pinned" runs only hashes you listed in SAVE.PinnedHashes after
--                reviewing the code; "tofu" (default) pins the hash on first use and refuses a
--                CHANGED download later. TOFU cannot protect the very first download: for that,
--                review the code and pin its hash.
--   • version  : taken from the source text when it states one (heuristic); recorded in the pin.
--   • loaders  : a loader fetches and runs MORE code that cannot be verified here, so loaders are
--                skipped unless SAVE.AllowLoaders = true (or SaverTrust = "off").
-- ─── SHA-256 (pure Luau, time-sliced) ─────────────────────
-- Used to fingerprint downloaded saver code. Verified against known vectors (see tests).
local SHA_K = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}
local SHA_H = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }

local function sha256Hex(data, yieldFn)
	local band, bxor, bnot, rrotate, rshift = bit32.band, bit32.bxor, bit32.bnot, bit32.rrotate, bit32.rshift
	local MOD = 4294967296
	local h0, h1, h2, h3, h4, h5, h6, h7 = SHA_H[1], SHA_H[2], SHA_H[3], SHA_H[4], SHA_H[5], SHA_H[6], SHA_H[7], SHA_H[8]
	local len = #data
	local fullBlocks = len // 64
	-- tail = remaining bytes + 0x80 + zero padding + 64-bit big-endian bit length
	local rem = len - fullBlocks * 64
	local padLen = (rem < 56) and (64 - rem) or (128 - rem)
	local bits = len * 8
	local lenBytes = {}
	for i = 8, 1, -1 do
		lenBytes[i] = bits % 256
		bits = bits // 256
	end
	local tail = data:sub(fullBlocks * 64 + 1) .. "\128" .. string.rep("\0", padLen - 9) .. string.char(table.unpack(lenBytes))
	local totalBlocks = fullBlocks + #tail // 64
	local w = table.create(64, 0)
	local sliceStart = os.clock()

	for blockIndex = 0, totalBlocks - 1 do
		local bytes
		if blockIndex < fullBlocks then
			bytes = { string.byte(data, blockIndex * 64 + 1, blockIndex * 64 + 64) }
		else
			local off = (blockIndex - fullBlocks) * 64
			bytes = { string.byte(tail, off + 1, off + 64) }
		end
		for i = 1, 16 do
			local j = (i - 1) * 4
			w[i] = bytes[j + 1] * 16777216 + bytes[j + 2] * 65536 + bytes[j + 3] * 256 + bytes[j + 4]
		end
		for i = 17, 64 do
			local w15, w2 = w[i - 15], w[i - 2]
			local s0 = bxor(rrotate(w15, 7), rrotate(w15, 18), rshift(w15, 3))
			local s1 = bxor(rrotate(w2, 17), rrotate(w2, 19), rshift(w2, 10))
			w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % MOD
		end
		local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
		for i = 1, 64 do
			local S1 = bxor(rrotate(e, 6), rrotate(e, 11), rrotate(e, 25))
			local ch = bxor(band(e, f), band(bnot(e), g))
			local t1 = (h + S1 + ch + SHA_K[i] + w[i]) % MOD
			local S0 = bxor(rrotate(a, 2), rrotate(a, 13), rrotate(a, 22))
			local maj = bxor(band(a, b), band(a, c), band(b, c))
			local t2 = (S0 + maj) % MOD
			h, g, f, e, d, c, b, a = g, f, e, (d + t1) % MOD, c, b, a, (t1 + t2) % MOD
		end
		h0, h1, h2, h3 = (h0 + a) % MOD, (h1 + b) % MOD, (h2 + c) % MOD, (h3 + d) % MOD
		h4, h5, h6, h7 = (h4 + e) % MOD, (h5 + f) % MOD, (h6 + g) % MOD, (h7 + h) % MOD

		if yieldFn and blockIndex % 64 == 63 and os.clock() - sliceStart >= SAVE.SliceSeconds then
			yieldFn()
			sliceStart = os.clock()
		end
	end
	return string.format("%08x%08x%08x%08x%08x%08x%08x%08x", h0, h1, h2, h3, h4, h5, h6, h7)
end



local function sanityCheckSource(rawSrc)
	if type(rawSrc) ~= "string" then
		return false, "not a string"
	end
	local src: string = rawSrc
	if #src < SAVE.MinSourceBytes then
		return false, "too small (" .. #src .. " bytes)"
	end
	if #src > SAVE.MaxSourceBytes then
		return false, "too large (" .. #src .. " bytes, limit " .. SAVE.MaxSourceBytes .. ")"
	end
	local head = src:sub(1, 300):lower()
	if head:match("^%s*<!doctype") or head:match("^%s*<html") or head:sub(1, 3) == "404" then
		return false, "looks like an error or HTML page, not Luau code"
	end
	if string.find(src, "\0", 1, true) then
		return false, "contains NUL bytes (binary data, not source)"
	end
	if utf8.len(src) == nil then
		return false, "not valid UTF-8"
	end
	return true
end

local function extractVersion(src)
	local head = src:sub(1, 20000)
	local v = head:match("[Vv]ersion%s*[=:]%s*[\"']([%w%._%-+]+)[\"']")
		or head:match("@version%s+([%w%._%-+]+)")
		or head:match("[Vv]ersion%s*[=:]%s*(%d[%w%._%-+]*)")
	return v or "unknown"
end

local function loadPinFile()
	local pins = {}
	if typeof(readfile) == "function" and typeof(isfile) == "function" then
		local okH, has = pcall(isfile, SAVE.PinFile)
		if okH and has then
			local okR, text = pcall(readfile, SAVE.PinFile)
			if okR and type(text) == "string" then
				for line in text:gmatch("[^\r\n]+") do
					local sha, size, ver, seen = line:match("^(%x+)\t(%d+)\t([^\t]*)\t([^\t]*)")
					if sha and #sha == 64 then
						pins[sha:lower()] = { size = tonumber(size), version = ver, seen = seen }
					end
				end
			end
		end
	end
	return pins
end

local function appendPin(info, origin)
	if typeof(writefile) ~= "function" then
		return false
	end
	local existing = ""
	if typeof(readfile) == "function" and typeof(isfile) == "function" then
		local okH, has = pcall(isfile, SAVE.PinFile)
		if okH and has then
			local okR, text = pcall(readfile, SAVE.PinFile)
			if okR and type(text) == "string" then
				existing = text
				if #existing > 0 and existing:sub(-1) ~= "\n" then
					existing = existing .. "\n"
				end
			end
		end
	end
	local line = string.format("%s\t%d\t%s\t%s\t%s\n", info.sha, info.size, info.version, os.date("%Y-%m-%d %H:%M:%S"), origin)
	return pcall(writefile, SAVE.PinFile, existing .. line)
end

local function pinnedSet()
	local set = {}
	for _, p in ipairs(SAVE.PinnedHashes) do
		if type(p) == "table" and type(p.sha256) == "string" and #p.sha256 == 64 then
			set[p.sha256:lower()] = { version = p.version or "?", seen = "SAVE.PinnedHashes" }
		end
	end
	return set
end

-- returns info {sha, size, version, status} or nil, refusalMessage
local function verifySaverSource(src, origin)
	local okS, why = sanityCheckSource(src)
	if not okS then
		return nil, "sanity check failed: " .. why
	end
	local okH, sha = pcall(sha256Hex, src, task.wait)
	if not okH then
		return nil, "could not fingerprint the download (" .. tostring(sha) .. ")"
	end
	local info = { sha = sha, size = #src, version = extractVersion(src) }
	local short = sha:sub(1, 12)
	local mode = SAVE.SaverTrust

	if mode == "off" then
		info.status = "NOT verified (SaverTrust = off)"
		return info
	end
	local configured = pinnedSet()
	if mode == "pinned" then
		if next(configured) == nil then
			return nil, string.format(
				"SaverTrust = pinned but SAVE.PinnedHashes is empty. This code is sha256 %s (version %s, %d bytes). Review it, then add the hash to SAVE.PinnedHashes",
				sha, info.version, info.size
			)
		end
		if configured[sha] then
			info.status = "verified: matches a pinned hash"
			return info
		end
		return nil, string.format("REFUSED: sha256 %s is not in SAVE.PinnedHashes (version %s, %d bytes)", sha, info.version, info.size)
	elseif mode == "tofu" then
		local pins = loadPinFile()
		for h, v in pairs(configured) do
			pins[h] = v
		end
		if next(pins) == nil then
			local persisted = appendPin(info, origin)
			info.status = persisted and ("first use: pinned sha256 " .. short .. "…") or ("first use: accepted, pin NOT saved (no writefile) sha256 " .. short .. "…")
			return info
		end
		if pins[sha] then
			info.status = "verified: matches pin (first seen " .. tostring(pins[sha].seen) .. ")"
			return info
		end
		local known = {}
		for h in pairs(pins) do
			known[#known + 1] = h:sub(1, 12) .. "…"
		end
		table.sort(known)
		return nil, string.format(
			"REFUSED: the saver code CHANGED since first use. Now sha256 %s (version %s, %d bytes); pinned: %s. If this is a legitimate update, review it and add the new hash to SAVE.PinnedHashes (or delete %s)",
			sha, info.version, info.size, table.concat(known, ", "), SAVE.PinFile
		)
	end
	return nil, "unknown SAVE.SaverTrust value '" .. tostring(mode) .. "' (use \"tofu\", \"pinned\" or \"off\")"
end

local function loadSource(src)
	if typeof(loadstring) ~= "function" then
		return nil, "no loadstring"
	end
	local fn, err = loadstring(src, "saveinstance")
	if not fn then
		return nil, "does not compile: " .. tostring(err)
	end
	local ok, ret = pcall(fn)
	if not ok then
		return nil, "failed while loading: " .. tostring(ret)
	end
	local callable = asCallable(ret)
	if not callable then
		return nil, "loader returned " .. typeof(ret)
	end
	return callable
end

-- returns saverFn, label, isNative, integrityText   — or nil, errorText
local function resolveSaver()
	local notes = {}
	local function try(src, origin, label)
		local info, refusal = verifySaverSource(src, origin)
		if not info then
			warn("[FW] saver " .. origin .. ": " .. refusal)
			table.insert(notes, origin .. ": " .. refusal)
			return nil
		end
		local fn, err = loadSource(src) -- executes the exact bytes that were hashed
		if not fn then
			table.insert(notes, origin .. ": " .. tostring(err))
			return nil
		end
		local text = string.format("sha256 %s…, version %s, %s", info.sha:sub(1, 12), info.version, info.status)
		print("[FW] saver " .. origin .. ": " .. text)
		return fn, label .. " (" .. text .. ")", text
	end

	for i, url in ipairs(SAVE.Urls) do
		local origin = "url #" .. i
		if SAVE.SaverTrust ~= "off" and url:sub(1, 8) ~= "https://" then
			table.insert(notes, origin .. ": skipped, not HTTPS")
		elseif SAVE.SaverTrust ~= "off" and SAVE.LoaderUrls[url] and not SAVE.AllowLoaders then
			table.insert(notes, origin .. ": skipped, it is a loader that downloads and runs more code which cannot be verified here (SAVE.AllowLoaders = true to allow)")
		else
			local body = httpFetch(url)
			if body then
				local fn, label, text = try(body, origin, "USSI via " .. origin)
				if fn then
					return fn, label, false, text
				end
			else
				table.insert(notes, origin .. ": no response")
			end
		end
		task.wait()
	end
	if typeof(readfile) == "function" and typeof(isfile) == "function" then
		local okHas, has = pcall(isfile, SAVE.CachePath)
		if okHas and has then
			local okRead, cached = pcall(readfile, SAVE.CachePath)
			if okRead and type(cached) == "string" then
				local fn, label, text = try(cached, "local cache", "USSI from local cache")
				if fn then
					return fn, label, false, text
				end
			else
				table.insert(notes, "cache: unreadable")
			end
		else
			table.insert(notes, "cache: none")
		end
	end
	if typeof(saveinstance) == "function" then
		return saveinstance, "native saveinstance (executor built-in, not downloaded code)", true, "built-in executor function"
	end
	return nil, "no saver available (" .. table.concat(notes, "; ") .. "; no native saveinstance)"
end

-- ─── scan + copy check ────────────────────────────────────
-- The saver reports nothing per item, so the "copy check" is MY pass over the things that decide
-- whether a saved place behaves. ✓ = readable on this client right before saving; it does not
-- prove the saver wrote the item.
--
-- Every problem carries a KIND so platform limits are never confused with tool bugs:
--   platform = Roblox never gives clients this data. Not a copy error, not recoverable from here.
--   config   = a setting/state that commonly differs in a copy; the Studio helper can align it.
--   tool     = my check or the executor could not read it (could be a bug on our side).
local CAT_LABEL = { script = "SC", prompt = "PP", gui = "UI", folder = "F", asset = "AS", env = "EN", geo = "GE" }
local CAT_NAME = {
	script = "Scripts",
	prompt = "ProximityPrompts",
	gui = "UIs (LayerCollectors)",
	folder = "Workspace folders",
	asset = "Assets (images / meshes / sounds / animations)",
	env = "Environment (server services, character, chat, camera, StarterGui)",
	geo = "Collision geometry (MeshPart / Union)",
}
local CAT_ORDER = { "script", "prompt", "gui", "folder", "asset", "env", "geo" }

local SCRIPT_CLASSES = { Script = true, LocalScript = true, ModuleScript = true }
local GUI_CLASSES = { ScreenGui = true, BillboardGui = true, SurfaceGui = true }
local GEO_CLASSES = { MeshPart = true, UnionOperation = true, NegateOperation = true, IntersectOperation = true }
local PROMPT_PROPS = {
	"ActionText", "ObjectText", "HoldDuration", "MaxActivationDistance", "Enabled",
	"RequiresLineOfSight", "KeyboardKeyCode", "GamepadKeyCode", "Exclusivity", "Style",
	"ClickablePrompt", "UIOffset",
}
-- content properties per class (exact ClassName match)
local ASSET_PROPS = {
	ImageLabel = { "Image" },
	ImageButton = { "Image", "HoverImage", "PressedImage" },
	Decal = { "Texture" },
	Texture = { "Texture" },
	MeshPart = { "MeshId", "TextureID" },
	SpecialMesh = { "MeshId", "TextureId" },
	Sound = { "SoundId" },
	Animation = { "AnimationId" },
	Shirt = { "ShirtTemplate" },
	Pants = { "PantsTemplate" },
	ShirtGraphic = { "Graphic" },
	Sky = { "SkyboxBk", "SkyboxDn", "SkyboxFt", "SkyboxLf", "SkyboxRt", "SkyboxUp", "SunTextureId", "MoonTextureId" },
	ParticleEmitter = { "Texture" },
	Beam = { "Texture" },
	Trail = { "Texture" },
	SurfaceAppearance = { "ColorMap", "NormalMap", "MetalnessMap", "RoughnessMap" },
	VideoFrame = { "Video" },
}
-- properties captured into the Studio helper so it can compare the copy against the original
local STARTERPLAYER_PROPS = {
	"AutoJumpEnabled", "CameraMaxZoomDistance", "CameraMinZoomDistance", "CameraMode",
	"CharacterJumpHeight", "CharacterJumpPower", "CharacterMaxSlopeAngle", "CharacterUseJumpPower",
	"CharacterWalkSpeed", "DevCameraOcclusionMode", "DevComputerCameraMovementMode",
	"DevComputerMovementMode", "EnableMouseLockOption", "HealthDisplayDistance",
	"LoadCharacterAppearance", "NameDisplayDistance", "UserEmotesEnabled",
}
local STARTERGUI_PROPS = { "ResetPlayerGuiOnSpawn", "ShowDevelopmentGui" }
local SCRIPTED_CAMERA_TYPES = { Scriptable = true, Fixed = true, Attach = true, Watch = true, Track = true, Follow = true }
local UNION_HIDDEN_PROPS = { "MeshData2", "MeshData", "ChildData2", "ChildData", "PhysicsData", "AssetId" }

local copyReport = "" -- latest report text, opened by the Report button
local curScan = nil -- scan state used by inspectRaw (set for the duration of scanTree)

local function normValue(v)
	local t = typeof(v)
	if t == "EnumItem" then
		return tostring(v)
	elseif t == "number" or t == "boolean" or t == "string" then
		return v
	end
	return tostring(v)
end

local function readProp(obj, prop)
	local ok, v = pcall(function()
		return obj[prop]
	end)
	return ok, v
end

local function getService(name)
	local ok, svc = pcall(game.GetService, game, name)
	if ok and svc then
		return svc
	end
	return nil
end

local function assetKey(v)
	if type(v) ~= "string" or v == "" then
		return nil
	end
	local id = v:match("^rbxassetid://(%d+)") or v:match("[%?&]id=(%d+)") or v:match("^(%d+)$")
	if id then
		return "rbxassetid://" .. id
	end
	return nil -- rbxasset:// (built-in), rbxthumb://, empty or unknown forms are not checked
end

local function collectAssets(inst, props)
	local scan = curScan
	for _, prop in ipairs(props) do
		local ok, v = readProp(inst, prop)
		local key = ok and assetKey(v)
		if key then
			local a = scan.assets[key]
			if a then
				a.n = a.n + 1
				if prop == "MeshId" then
					a.meshRefs = a.meshRefs + 1
				end
			elseif #scan.assetList < SAVE.MaxAssets then
				a = { key = key, prop = prop, inst = inst, class = inst.ClassName, n = 1, meshRefs = (prop == "MeshId") and 1 or 0 }
				scan.assets[key] = a
				scan.assetList[#scan.assetList + 1] = a
			else
				scan.assetsTruncated = true
			end
		end
	end
end

-- structured path (array of names): dots in names stay unambiguous for the Studio helper
local function pathSegments(inst)
	local segs, cur = {}, inst
	for _ = 1, 200 do
		if cur == nil or cur == game then
			break
		end
		table.insert(segs, 1, cur.Name)
		cur = cur.Parent
	end
	return segs
end

local function collectGeo(inst, class)
	local scan = curScan
	if class == "MeshPart" then
		scan.meshParts = scan.meshParts + 1
		local okM, mid = readProp(inst, "MeshId")
		if okM and mid == "" then
			scan.meshEmpty = scan.meshEmpty + 1
		end
	else
		scan.unions = scan.unions + 1
		if #scan.unionSample < SAVE.GeoSample then
			scan.unionSample[#scan.unionSample + 1] = inst
		end
	end
	local ok, fid = readProp(inst, "CollisionFidelity")
	if ok and fid ~= nil and fid ~= Enum.CollisionFidelity.Default then
		scan.fidelityNonDefault = scan.fidelityNonDefault + 1
		if #scan.fidelity < SAVE.MaxFidelityRecords then
			local okP, path = pcall(inst.GetFullName, inst)
			scan.fidelity[#scan.fidelity + 1] = { path = okP and path or "?", segments = pathSegments(inst), value = tostring(fid), class = class }
		end
	end
end

-- one pcall per instance: collects assets / geometry / spawns and returns the item category
local function inspectRaw(inst)
	local class = inst.ClassName
	local assetProps = ASSET_PROPS[class]
	if assetProps and SAVE.CheckAssets then
		collectAssets(inst, assetProps)
	end
	if GEO_CLASSES[class] then
		collectGeo(inst, class)
	end
	if class == "SpawnLocation" then
		curScan.spawns = curScan.spawns + 1
	end
	if SCRIPT_CLASSES[class] then
		return "script"
	elseif class == "ProximityPrompt" then
		return "prompt"
	elseif GUI_CLASSES[class] then
		return "gui"
	elseif class == "Folder" and inst:IsDescendantOf(workspace) then
		return "folder"
	end
	return nil
end

-- Walks the whole tree without a recursion stack, yielding every SliceSeconds.
-- Skips CoreGui / CorePackages (not saveable, their scripts can never decompile) and this window.
local function scanTree(onProgress, run)
	local skip = { [CoreGui] = true, [Gui] = true }
	local okCp, corePackages = pcall(game.FindFirstChild, game, "CorePackages")
	if okCp and corePackages then
		skip[corePackages] = true
	end

	local scan = {
		count = 0, scripts = 0, items = {}, itemsTruncated = false,
		assets = {}, assetList = {}, assetsTruncated = false,
		spawns = 0, meshParts = 0, meshEmpty = 0, unions = 0, unionSample = {},
		fidelity = {}, fidelityNonDefault = 0,
	}
	curScan = scan

	local stack, top = {}, 0
	local function push(inst)
		top = top + 1
		stack[top] = inst
	end
	for _, c in ipairs(game:GetChildren()) do
		push(c)
	end
	if typeof(getnilinstances) == "function" then
		local ok, nils = pcall(getnilinstances)
		if ok and type(nils) == "table" then
			for _, c in ipairs(nils) do
				push(c)
			end
		end
	end

	local sliceStart = os.clock()
	while top > 0 and scan.count < SAVE.MaxInstances and not (run and run.cancelled) do
		local inst = stack[top]
		stack[top] = nil
		top = top - 1

		if not skip[inst] then
			scan.count = scan.count + 1
			local okC, cat = pcall(inspectRaw, inst)
			if okC and cat then
				if cat == "script" then
					scan.scripts = scan.scripts + 1
				end
				if #scan.items < SAVE.MaxItems then
					scan.items[#scan.items + 1] = { inst = inst, cat = cat }
				else
					scan.itemsTruncated = true
				end
			end
			local okK, kids = pcall(inst.GetChildren, inst)
			if okK then
				for i = 1, #kids do
					push(kids[i])
				end
			end
		end

		if os.clock() - sliceStart >= SAVE.SliceSeconds then
			onProgress(scan.count, top)
			task.wait()
			sliceStart = os.clock()
		end
	end
	scan.truncated = top > 0
	curScan = nil
	return scan
end

-- returns "strong" (clear failure text), "weak" (vague hint) or nil. Heuristic: first line only.
local function decompileErrorLevel(src)
	local head = src:sub(1, 200):lower()
	if head:sub(1, 2) ~= "--" then
		return nil
	end
	local firstLine = head:match("^[^\n]*") or head
	for _, w in ipairs({ "failed to decompile", "decompilation failed", "decompiler error", "unable to decompile", "cannot decompile", "decompile timed out", "decompile timeout" }) do
		if firstLine:find(w, 1, true) then
			return "strong"
		end
	end
	for _, w in ipairs({ "fail", "error", "timed out", "timeout", "unable", "not supported" }) do
		if firstLine:find(w, 1, true) then
			return "weak"
		end
	end
	return nil
end

-- ── server-side detection (#3): class + RunContext + ancestry, never a blind guess ──
--   LocalScript                → never server-side.
--   anything inside ServerStorage / ServerScriptService → server-only container (never replicated).
--   Script, RunContext Legacy/Server → server-side.   Script, RunContext Client/Plugin → NOT server-side.
--   Script, RunContext unreadable → no evidence: NOT assumed server-side (checked like any script).
--   ModuleScript → server-side only through its container.
-- Even with evidence, readable bytecode means the executor CAN see the code, so it is checked normally.
local SERVER_CONTAINERS = { ServerStorage = true, ServerScriptService = true }
local CAMERA_MARKERS = { "CurrentCamera", "CameraType", "CameraSubject" }

local function serverContainerOf(inst)
	local cur = inst
	for _ = 1, 100 do
		local okP, parent = readProp(cur, "Parent")
		if not okP or parent == nil then
			return nil
		end
		local okC, class = readProp(parent, "ClassName")
		if okC and SERVER_CONTAINERS[class] then
			return class
		end
		cur = parent
	end
	return nil
end

local function serverEvidence(inst, class)
	if class == "LocalScript" then
		return nil
	end
	local container = serverContainerOf(inst)
	if container then
		return "inside " .. container
	end
	if class == "Script" then
		local okR, rc = readProp(inst, "RunContext")
		if okR and rc ~= nil then
			if rc == Enum.RunContext.Legacy or rc == Enum.RunContext.Server then
				return "RunContext=" .. (tostring(rc):match("([%w_]+)$") or "?")
			end
			return nil -- Client / Plugin
		end
	end
	return nil
end

-- ── camera detection (#4): script content AND failures, regardless of the script's name ──
local function cameraHitInText(text, isBytecode)
	local hit = false
	for _, marker in ipairs(CAMERA_MARKERS) do
		if string.find(text, marker, 1, true) then
			hit = true
			break
		end
	end
	if not hit then
		return nil
	end
	local writes = nil
	if not isBytecode then
		writes = string.find(text, "CameraType%s*=%s*[^=]") ~= nil or string.find(text, "CameraSubject%s*=%s*[^=]") ~= nil
	end
	return { writes = writes }
end

local function recordCamera(V, inst, hit, via)
	V.cameraCount = V.cameraCount + 1
	if hit.writes then
		V.cameraWriters = V.cameraWriters + 1
	end
	if #V.cameraScripts < 50 then
		local okP, p = pcall(inst.GetFullName, inst)
		V.cameraScripts[#V.cameraScripts + 1] = { path = okP and p or "?", via = via, writes = hit.writes }
	end
end

-- identifiers survive in bytecode string constants, so a script whose decompile failed can still be recognised
local function scanBytecodeForCamera(V, inst)
	if typeof(getscriptbytecode) ~= "function" then
		return
	end
	local ok, bc = pcall(getscriptbytecode, inst)
	if ok and type(bc) == "string" and #bc > 0 then
		local hit = cameraHitInText(bc, true)
		if hit then
			recordCamera(V, inst, hit, "bytecode strings (heuristic)")
			V.cameraSuspect[inst] = "its bytecode references the camera"
		end
	end
end

-- returns state ("ok" | "warn" | "bad"), note, kind
local function checkScript(inst, V)
	local okC, class = readProp(inst, "ClassName")
	if okC then
		local okE, evidence = pcall(serverEvidence, inst, class)
		if okE and evidence then
			local hasBytes = false
			if typeof(getscriptbytecode) == "function" then
				local okB, bc = pcall(getscriptbytecode, inst)
				hasBytes = okB and type(bc) == "string" and #bc > 0
			end
			if not hasBytes then
				V.serverScripts = V.serverScripts + 1
				return "warn", string.format("server-side %s (%s): Roblox never sends server script source to clients, so the saved script will be empty", class, evidence), "platform"
			end
			V.serverReadable = V.serverReadable + 1 -- looked server-side but the executor can read it: checked normally
		end
	end

	local cameraDone = false
	local function finish(state, note, kind)
		if state ~= "ok" and not cameraDone then
			scanBytecodeForCamera(V, inst)
		end
		return state, note, kind
	end

	if typeof(decompile) == "function" then
		local done, ok, res = false, false, nil
		task.spawn(function()
			ok, res = pcall(decompile, inst)
			done = true
		end)
		local t0 = os.clock()
		while not done and os.clock() - t0 < SAVE.DecompileTimeout do
			task.wait()
		end
		if not done then
			return finish("bad", "decompile timed out (>" .. SAVE.DecompileTimeout .. "s)", "tool")
		end
		if ok and type(res) == "string" then
			if res == "" then
				return finish("warn", "decompiler returned empty source", "tool")
			end
			local level = decompileErrorLevel(res)
			if level == "strong" then
				-- an error comment is not source: fall back to the bytecode scan for camera use
				return finish("bad", "decompiler returned an error comment instead of code", "tool")
			end
			local hit = cameraHitInText(res, false)
			if hit then
				recordCamera(V, inst, hit, "source")
				cameraDone = true
			end
			if level == "weak" then
				return "warn", "first line looks like a decompiler error (heuristic)", "tool"
			end
			return "ok"
		end
	end
	local okS, src = readProp(inst, "Source")
	if okS and type(src) == "string" and src ~= "" then
		local hit = cameraHitInText(src, false)
		if hit then
			recordCamera(V, inst, hit, "source")
		end
		return "ok", ".Source"
	end
	if typeof(getscriptbytecode) == "function" then
		local okB, bc = pcall(getscriptbytecode, inst)
		if okB and type(bc) == "string" and #bc > 0 then
			return finish("warn", "bytecode only (no source)", "tool")
		end
	end
	return finish("bad", "no source: decompile, .Source and bytecode all failed", "tool")
end

local function checkPrompt(inst)
	local missing, enabled = {}, true
	for _, prop in ipairs(PROMPT_PROPS) do
		local ok, v = readProp(inst, prop)
		if not ok then
			missing[#missing + 1] = prop
		elseif prop == "Enabled" then
			enabled = v
		end
	end
	if #missing > 0 then
		return "bad", "unreadable: " .. table.concat(missing, ", "), "tool"
	end
	if enabled == false then
		return "warn", "Enabled=false at copy time (the game may toggle it)", "config"
	end
	return "ok"
end

local function checkFolder(inst)
	local ok, first = pcall(inst.FindFirstChildWhichIsA, inst, "Instance")
	if not ok then
		return "bad", "unreadable", "tool"
	end
	if not first then
		return "warn", "empty on this client (server-filled or streamed out)", "platform"
	end
	return "ok"
end

local function checkGui(V, inst)
	local state, notes, kind = "ok", {}, "config"
	local okE, enabled = readProp(inst, "Enabled")
	if okE and enabled == false then
		state = "warn"
		notes[#notes + 1] = "Enabled=false at copy time"
	end
	local okD, desc = pcall(inst.GetDescendants, inst)
	if okD then
		local failed, warned, total = 0, 0, 0
		for _, d in ipairs(desc) do
			local st = V.scriptState[d]
			if st then
				total = total + 1
				if st == "bad" then
					failed = failed + 1
				elseif st == "warn" then
					warned = warned + 1
				end
			end
		end
		if failed > 0 then
			state, kind = "bad", "tool"
			notes[#notes + 1] = failed .. " of " .. total .. " script(s) inside failed the check"
		elseif warned > 0 then
			if state == "ok" then
				state = "warn"
			end
			notes[#notes + 1] = warned .. " of " .. total .. " script(s) inside have warnings"
		end
	end
	local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if pg and inst.Parent == pg and not SAVE.RuntimeGuiIgnore[inst.Name] then
		local sg = game:FindFirstChild("StarterGui")
		if sg and not sg:FindFirstChild(inst.Name) then
			if state == "ok" then
				state = "warn"
			end
			V.runtimeOnly[#V.runtimeOnly + 1] = inst
			notes[#notes + 1] = "runtime-only: lives in PlayerGui, not in StarterGui"
		end
	end
	return state, table.concat(notes, "; "), kind
end

local function shortenPath(path)
	if #path <= 70 then
		return path
	end
	local ok, start = pcall(utf8.offset, path, -69)
	if ok and start then
		return "…" .. path:sub(start)
	end
	return path
end

local function resetItemsUi()
	OkFill.Size = UDim2.new(0, 0, 1, 0)
	WarnFill.Size = UDim2.new(0, 0, 1, 0)
	BadFill.Size = UDim2.new(0, 0, 1, 0)
	ItemsLabel.Text = "waiting for scan…"
	ItemsCur.Text = ""
	LogLabel.Text = ""
end

local function refreshItemsUi(V, force)
	local now = os.clock()
	if not force and now - (V.lastUi or 0) < SAVE.UiInterval then
		return
	end
	V.lastUi = now
	if not Gui.Parent then
		return
	end
	local total = math.max(1, V.total)
	local okW, warnW, badW = V.ok / total, V.warn / total, V.bad / total
	OkFill.Size = UDim2.new(okW, 0, 1, 0)
	WarnFill.Position = UDim2.new(okW, 0, 0, 0)
	WarnFill.Size = UDim2.new(warnW, 0, 1, 0)
	BadFill.Position = UDim2.new(okW + warnW, 0, 0, 0)
	BadFill.Size = UDim2.new(badW, 0, 1, 0)
	local M = SAVE.Mark
	ItemsLabel.Text = string.format("copy check %d/%d   %s %d   %s %d   %s %d", V.done, V.total, M.ok, V.ok, M.warn, V.warn, M.bad, V.bad)
	ItemsCur.Text = V.cur
	LogLabel.Text = table.concat(V.log, "\n")
end

local function recordResult(V, item, state, note, kind)
	kind = kind or "tool"
	item.state, item.note = state, note
	item.kind = state ~= "ok" and kind or nil
	V.done = V.done + 1
	V[state] = V[state] + 1
	local pc = V.perCat[item.cat]
	if not pc then
		pc = { ok = 0, warn = 0, bad = 0 }
		V.perCat[item.cat] = pc
	end
	pc[state] = pc[state] + 1
	if item.cat == "script" then
		V.scriptState[item.inst] = state
	end

	local path = item.label
	if not path then
		local okP, p = pcall(item.inst.GetFullName, item.inst)
		path = okP and p or "[invalid]"
	end
	if state ~= "ok" then
		item.path = path
		if item.cat == "asset" and item.inst then
			local okP, full = pcall(item.inst.GetFullName, item.inst)
			item.path = path .. " @ " .. (okP and full or "?")
		end
		V.problems[#V.problems + 1] = item
	end
	local dim = '<font color="#' .. CFG.DimHex .. '">'
	local shown = note
	if note and state ~= "ok" then
		shown = kind .. ": " .. note
	end
	local line = string.format(
		'<font color="#%s">%s</font> %s%s</font> %s%s',
		SAVE.MarkHex[state], SAVE.Mark[state], dim, CAT_LABEL[item.cat], escapeRich(shortenPath(path)),
		shown and (" " .. dim .. "— " .. escapeRich(shown) .. "</font>") or ""
	)
	V.cur = line
	V.log[#V.log + 1] = line
	while #V.log > SAVE.LogLines do
		table.remove(V.log, 1)
	end
end

-- ─── runtime UI staging (reversible, adds only clones to this client's StarterGui) ───
local stagedClones = {}

local function stageRuntimeGuis(V)
	local result = { staged = {}, skipped = {} }
	local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
	local sg = game:FindFirstChild("StarterGui")
	if not (pg and sg) then
		return result
	end
	for _, gui in ipairs(V.runtimeOnly) do
		local name = safeName(gui)
		if #result.staged >= SAVE.MaxStagedGuis then
			result.skipped[#result.skipped + 1] = { name = name, why = "MaxStagedGuis reached" }
		else
			local okClone, clone = pcall(gui.Clone, gui)
			if not okClone or not clone then
				result.skipped[#result.skipped + 1] = { name = name, why = "not clonable (Archivable=false or protected)" }
			else
				local okP = pcall(function()
					clone.Parent = sg
				end)
				if okP and clone.Parent == sg then
					stagedClones[#stagedClones + 1] = clone
					result.staged[#result.staged + 1] = name
				else
					pcall(clone.Destroy, clone)
					result.skipped[#result.skipped + 1] = { name = name, why = "could not parent into StarterGui" }
				end
			end
		end
	end
	return result
end

-- removes ONLY the clones staged above; never touches anything that existed before
local function unstageRuntimeGuis()
	local n = 0
	for i = #stagedClones, 1, -1 do
		pcall(stagedClones[i].Destroy, stagedClones[i])
		stagedClones[i] = nil
		n = n + 1
	end
	return n
end

-- ─── environment audits ───────────────────────────────────
local function buildEnvItems(scan, V)
	local items, snap = {}, V.snap
	local function add(label, fn)
		items[#items + 1] = { cat = "env", label = label, fn = fn }
	end

	-- 1. server-side services
	for _, name in ipairs({ "ServerStorage", "ServerScriptService" }) do
		add(name, function()
			local svc = getService(name)
			if not svc then
				return "warn", "service not reachable from this client (Roblox platform limitation)", "platform"
			end
			local ok, kids = pcall(svc.GetChildren, svc)
			if ok and #kids > 0 then
				return "ok", #kids .. " children visible"
			end
			return "warn", "empty on clients: server-only content is never replicated (not a copy error)", "platform"
		end)
	end
	add("server-side Scripts", function()
		if V.serverScripts > 0 then
			return "warn", V.serverScripts .. " Script(s) run on the server and their code cannot reach clients; prompts, remotes, server-driven UI and spawning depend on them", "platform"
		end
		return "ok"
	end)

	-- 3. character spawning
	add("Players.CharacterAutoLoads", function()
		local ok, v = readProp(Players, "CharacterAutoLoads")
		local okR, respawn = readProp(Players, "RespawnTime")
		if okR and respawn ~= nil then
			snap.players.RespawnTime = normValue(respawn)
		end
		if not ok or v == nil then
			return "warn", "this client cannot read CharacterAutoLoads; check Players in Studio (Run mode never spawns a character; Play does)", "platform"
		end
		snap.players.CharacterAutoLoads = v
		if v == false then
			return "warn", "false: the original spawned characters from server code (not copyable), so the copy has no spawner. Set it to true in Studio (helper: FIX.CharacterAutoLoads)", "config"
		end
		return "ok"
	end)
	add("spawn points", function()
		local ch = LocalPlayer.Character
		if ch then
			local okP, cf = pcall(ch.GetPivot, ch)
			if okP and cf then
				snap.character = { pos = { cf.Position.X, cf.Position.Y, cf.Position.Z } }
			end
		end
		if scan.spawns == 0 then
			return "warn", "no SpawnLocation exists on this client; Studio would spawn characters at the origin, maybe under the map (helper: FIX.AddSpawn uses where you stood)", "config"
		end
		return "ok"
	end)
	add("StarterPlayer settings", function()
		local sp = getService("StarterPlayer")
		if not sp then
			return "warn", "StarterPlayer not reachable from this client", "tool"
		end
		local got = 0
		for _, prop in ipairs(STARTERPLAYER_PROPS) do
			local ok, v = readProp(sp, prop)
			if ok and v ~= nil then
				snap.starterPlayer[prop] = normValue(v)
				got = got + 1
			end
		end
		if got == 0 then
			return "warn", "no StarterPlayer property could be read", "tool"
		end
		return "ok"
	end)

	-- 4. StarterGui / PlayerGui
	add("StarterGui interfaces", function()
		local sg = getService("StarterGui")
		if sg then
			for _, prop in ipairs(STARTERGUI_PROPS) do
				local ok, v = readProp(sg, prop)
				if ok and v ~= nil then
					snap.starterGui[prop] = normValue(v)
				end
			end
		end
		if #V.runtimeOnly == 0 then
			return "ok"
		end
		if not SAVE.StageRuntimeGuis then
			return "warn", #V.runtimeOnly .. " runtime-only UI(s) exist only in PlayerGui and may be missing from the copy (staging is off: SAVE.StageRuntimeGuis)", "config"
		end
		local r = stageRuntimeGuis(V)
		V.staging = r
		snap.stagedGuis = r.staged
		local msg = string.format("staged %d runtime-only UI(s) into StarterGui for the save (clones, removed afterwards)", #r.staged)
		if #r.skipped > 0 then
			msg = msg .. string.format("; %d skipped (%s)", #r.skipped, r.skipped[1].why)
		end
		return "warn", msg .. ". Mitigation only: whether they are in the file is unverified until you open it in Studio", "config"
	end)

	-- 5. chat
	add("chat systems", function()
		local tcs, chat = getService("TextChatService"), getService("Chat")
		if tcs then
			for _, p in ipairs({ "ChatVersion", "CreateDefaultTextChannels", "CreateDefaultCommands" }) do
				local ok, v = readProp(tcs, p)
				if ok and v ~= nil then
					snap.chat[p] = normValue(v)
				end
			end
		end
		if chat then
			local ok, v = readProp(chat, "LoadDefaultChat")
			if ok and v ~= nil then
				snap.chat.LoadDefaultChat = v
			end
		end
		local legacy = {}
		if chat then
			local okK, kids = pcall(chat.GetChildren, chat)
			if okK then
				for _, k in ipairs(kids) do
					legacy[#legacy + 1] = safeName(k)
				end
			end
		end
		local hasTcsObjects = false
		if tcs then
			local okK, kids = pcall(tcs.GetChildren, tcs)
			hasTcsObjects = okK and #kids > 0
		end
		local ver = snap.chat.ChatVersion
		if ver == nil and snap.chat.LoadDefaultChat == nil then
			return "warn", "this client could not read ChatVersion or LoadDefaultChat; check Chat / TextChatService in Studio", "tool"
		end
		local usesTcs = ver == "Enum.ChatVersion.TextChatService"
		if usesTcs and #legacy > 0 then
			return "warn", "TextChatService is active but Chat also holds objects (" .. table.concat(legacy, ", ") .. "): both systems are present and may conflict. Nothing was deleted or modified (helper: FIX.Chat only restores the original ChatVersion / LoadDefaultChat)", "config"
		elseif (not usesTcs) and hasTcsObjects then
			return "warn", "legacy Chat is active but TextChatService also holds objects: both systems are present and may conflict. Nothing was deleted or modified (helper: FIX.Chat only restores the original values)", "config"
		end
		return "ok"
	end)

	-- 7. camera
	add("camera state", function()
		local cam = workspace.CurrentCamera
		if not cam then
			return "warn", "no CurrentCamera on this client", "tool"
		end
		local okT, t = readProp(cam, "CameraType")
		if okT and t ~= nil then
			snap.camera.type = normValue(t)
		end
		local okF, fov = readProp(cam, "FieldOfView")
		if okF and fov ~= nil then
			snap.camera.fov = normValue(fov)
		end
		local okS, subj = readProp(cam, "CameraSubject")
		if okS and subj ~= nil then
			snap.camera.subject = safeName(subj)
		end
		local okM, mode = readProp(LocalPlayer, "CameraMode")
		local notes = {}
		if okT and t ~= nil and SCRIPTED_CAMERA_TYPES[t.Name] then
			local who
			if V.cameraCount > 0 then
				who = string.format("%d script(s) touch the camera, %d of them write CameraType/CameraSubject, e.g. %s", V.cameraCount, V.cameraWriters, V.cameraScripts[1] and V.cameraScripts[1].path or "?")
			elseif #V.cameraFailed > 0 then
				who = "no readable camera script, but " .. #V.cameraFailed .. " suspected one(s) failed the check"
			else
				who = "no script that touches the camera was found; it may be driven from an unreadable or server-side script"
			end
			notes[#notes + 1] = "camera was scripted (" .. tostring(t.Name) .. ") when copied; the saved Camera keeps that type and may stay locked without the original camera scripts [" .. who .. "] (helper: FIX.Camera sets Custom, original kept in an attribute)"
		end
		if okM and mode ~= nil and tostring(mode):find("LockFirstPerson", 1, true) then
			notes[#notes + 1] = "player CameraMode is LockFirstPerson"
		end
		if #notes > 0 then
			return "warn", table.concat(notes, "; "), "config"
		end
		return "ok"
	end)
	add("camera scripts", function()
		-- both lists: scripts recognised by CONTENT (source or bytecode, any name) and failed suspects
		if V.cameraCount > 0 then
			V.info[#V.info + 1] = string.format("%d script(s) reference the camera (%d write CameraType/CameraSubject); first: %s via %s", V.cameraCount, V.cameraWriters, V.cameraScripts[1] and V.cameraScripts[1].path or "?", V.cameraScripts[1] and V.cameraScripts[1].via or "?")
		end
		if #V.cameraFailed > 0 then
			table.sort(V.cameraFailed, function(a, b)
				return a.path < b.path
			end)
			local examples = {}
			for i = 1, math.min(3, #V.cameraFailed) do
				examples[i] = V.cameraFailed[i].path .. " (" .. V.cameraFailed[i].why .. ")"
			end
			return "warn", string.format("%d script(s) that control or are named after the camera failed the check, e.g. %s; the copy has no camera logic from them", #V.cameraFailed, table.concat(examples, "; ")), "tool"
		end
		return "ok"
	end)

	-- 6. collision geometry
	add("MeshPart collision", function()
		if scan.meshParts == 0 then
			return "ok"
		end
		local notes = {}
		if scan.meshEmpty > 0 then
			notes[#notes + 1] = scan.meshEmpty .. " MeshPart(s) have an empty MeshId (no mesh and no mesh collision)"
		end
		if V.failedMeshRefs > 0 then
			notes[#notes + 1] = V.failedMeshRefs .. " MeshPart/SpecialMesh reference(s) point at mesh assets that failed to load, so their collision shape is lost too"
		end
		if scan.fidelityNonDefault > 0 then
			V.info[#V.info + 1] = scan.fidelityNonDefault .. " MeshPart/Union(s) use a non-default CollisionFidelity; " .. #scan.fidelity .. " recorded in the Studio helper (FIX.CollisionFidelity restores them only if the copy differs)"
		end
		if #notes > 0 then
			return "warn", table.concat(notes, "; "), (V.failedMeshRefs > 0) and "platform" or "config"
		end
		return "ok"
	end)
	add("Union geometry", function()
		if scan.unions == 0 then
			return "ok"
		end
		if typeof(gethiddenproperty) ~= "function" then
			return "warn", scan.unions .. " Union/PartOperation(s) found but this executor has no gethiddenproperty, so their hidden shape data cannot be read: unions will likely save without shape/collision. Executor limitation; Studio cannot rebuild them", "tool"
		end
		local readable, sampled = 0, #scan.unionSample
		for _, u in ipairs(scan.unionSample) do
			for _, prop in ipairs(UNION_HIDDEN_PROPS) do
				local ok, v = pcall(gethiddenproperty, u, prop)
				if ok and type(v) == "string" and #v > 0 then
					readable = readable + 1
					break
				end
			end
		end
		if readable < sampled then
			return "warn", string.format("only %d of %d sampled Unions expose readable hidden shape data (property names are unverified for this Roblox version); the rest may save without shape/collision", readable, sampled), "tool"
		end
		return "ok"
	end)
	return items
end

-- ─── asset availability (ContentProvider) ─────────────────
local function assetOutcome(status)
	if status == nil then
		return "warn", "no answer from ContentProvider in time", "tool"
	elseif status == Enum.AssetFetchStatus.Success then
		return "ok"
	elseif status == Enum.AssetFetchStatus.Failure then
		return "warn", "failed to load on this client: private, moderated, deleted or not permitted. It is broken in the original too; it cannot be recovered from the client (Roblox platform limitation)", "platform"
	elseif status == Enum.AssetFetchStatus.TimedOut then
		return "warn", "timed out while loading (slow network, or not accessible)", "tool"
	end
	return "warn", "no final status (" .. tostring(status) .. ")", "tool"
end

-- PreloadAsync is given real Instances (#1); a still-valid Instance is required
local function isLiveInstance(inst)
	if typeof(inst) ~= "Instance" then
		return false, "not an Instance"
	end
	if not readProp(inst, "ClassName") then
		return false, "unreadable (destroyed or protected)"
	end
	return true
end

-- ─── the check pass ───────────────────────────────────────
-- maps progress onto the main bar between S.ScanEnd and S.VerifyEnd.
-- `run` (not the window) owns cancellation; closing the window never stops this (#2).
local function runVerify(scan, S, run)
	local buckets = { script = {}, prompt = {}, folder = {}, gui = {}, asset = {} }
	local total = 0
	for _, it in ipairs(scan.items) do
		if it.cat ~= "script" or SAVE.VerifyScripts then
			local b = buckets[it.cat]
			b[#b + 1] = it
			total = total + 1
		end
	end
	if SAVE.CheckAssets then
		for _, a in ipairs(scan.assetList) do
			buckets.asset[#buckets.asset + 1] = {
				cat = "asset", asset = a, inst = a.inst,
				label = a.key .. "  (" .. a.class .. "." .. a.prop .. ")",
			}
		end
		total = total + #buckets.asset
	end

	local V = {
		total = total, done = 0, ok = 0, warn = 0, bad = 0, log = {}, cur = "", perCat = {},
		scriptState = {}, problems = {}, skippedScripts = not SAVE.VerifyScripts,
		serverScripts = 0, serverReadable = 0,
		cameraScripts = {}, cameraFailed = {}, cameraSuspect = {}, cameraCount = 0, cameraWriters = 0,
		runtimeOnly = {}, info = {},
		failedMeshRefs = 0, failedAssets = {}, assetStatus = {}, staging = nil, platformNotes = {},
		workerErrors = 0, firstWorkerError = nil,
		snap = { players = {}, starterPlayer = {}, starterGui = {}, chat = {}, camera = {}, spawns = scan.spawns },
	}
	local envItems = buildEnvItems(scan, V)
	V.total = V.total + #envItems
	total = V.total

	local function tick(force)
		refreshItemsUi(V, force)
		setProgress(S.ScanEnd + (S.VerifyEnd - S.ScanEnd) * (V.done / math.max(1, total)), string.format("copy check… %d/%d", V.done, total))
	end
	local function workerFailed(err)
		V.workerErrors = V.workerErrors + 1
		V.firstWorkerError = V.firstWorkerError or tostring(err)
		warn("[FW] copy-check worker crashed (caught, other workers continue): " .. tostring(err))
	end

	-- scripts: a few async workers (decompilers often yield; each gets a timeout)
	local queue, qi, active = buckets.script, 0, 0
	local function scriptLoop()
		while not run.cancelled do
			qi = qi + 1
			local it = queue[qi]
			if not it then
				break
			end
			local ok, state, note, kind = pcall(checkScript, it.inst, V)
			if not ok then
				state, note, kind = "bad", "check crashed: " .. tostring(state), "tool"
			end
			recordResult(V, it, state, note, kind)
			if state ~= "ok" then
				local why = V.cameraSuspect[it.inst]
				if not why and safeName(it.inst):lower():find("camera", 1, true) then
					why = "named after the camera"
				end
				if why and #V.cameraFailed < 100 then
					local okP, p = pcall(it.inst.GetFullName, it.inst)
					V.cameraFailed[#V.cameraFailed + 1] = { path = okP and p or safeName(it.inst), why = why }
				end
			end
		end
	end
	local function scriptWorker()
		local ok, err = pcall(scriptLoop)
		if not ok then
			workerFailed(err)
		end
		active = active - 1 -- always runs, so the wait loop below can never hang on a dead worker
	end
	for _ = 1, math.min(SAVE.VerifyWorkers, #queue) do
		active = active + 1
		task.spawn(scriptWorker)
	end
	while active > 0 do
		tick(true)
		task.wait(0.1)
	end

	-- prompts, folders, then UIs (UIs read the script results)
	local sliceStart = os.clock()
	for _, spec in ipairs({ { "prompt", checkPrompt }, { "folder", checkFolder }, { "gui", checkGui } }) do
		local cat, fn = spec[1], spec[2]
		for _, it in ipairs(buckets[cat]) do
			if run.cancelled then
				break
			end
			local ok, state, note, kind
			if cat == "gui" then
				ok, state, note, kind = pcall(fn, V, it.inst)
			else
				ok, state, note, kind = pcall(fn, it.inst)
			end
			if not ok then
				state, note, kind = "bad", "check crashed: " .. tostring(state), "tool"
			end
			recordResult(V, it, state, (note ~= "" and note) or nil, kind)
			if os.clock() - sliceStart >= SAVE.SliceSeconds then
				tick(false)
				task.wait()
				sliceStart = os.clock()
			end
		end
	end

	-- assets: batches of real Instances through ContentProvider:PreloadAsync (#1).
	-- Results are tracked by content key from the callback, so every asset gets its own outcome.
	if #buckets.asset > 0 and not run.cancelled then
		local provider = getService("ContentProvider")
		local aq, ai, aActive = buckets.asset, 0, 0

		local function settle(it, state, note, kind)
			recordResult(V, it, state, note, kind)
			if kind == "platform" then
				V.failedMeshRefs = V.failedMeshRefs + it.asset.meshRefs
				if #V.failedAssets < SAVE.MaxFailedAssetRecords then
					local okP, full = pcall(it.inst.GetFullName, it.inst)
					V.failedAssets[#V.failedAssets + 1] = {
						key = it.asset.key, prop = it.asset.prop, class = it.asset.class,
						path = okP and full or "?", segments = pathSegments(it.inst),
					}
				end
			end
		end
		local function settleFromStatus(it, status)
			local state, note, kind = assetOutcome(status)
			settle(it, state, note, kind)
		end

		local function assetBatch(batch)
			local insts, seen, pending = {}, {}, {}
			for _, it in ipairs(batch) do
				local okI, whyI = isLiveInstance(it.inst)
				if not okI then
					settle(it, "warn", "the instance holding this asset reference is no longer valid (" .. whyI .. ")", "tool")
				else
					pending[#pending + 1] = it
					if not seen[it.inst] then
						seen[it.inst] = true
						insts[#insts + 1] = it.inst
					end
				end
			end
			if #pending == 0 then
				return
			end
			if not provider then
				for _, it in ipairs(pending) do
					settle(it, "warn", "ContentProvider not reachable; assets not checked", "tool")
				end
				return
			end
			local done, callErr = false, nil
			task.spawn(function()
				local okCall, err = pcall(function()
					provider:PreloadAsync(insts, function(contentId, status)
						V.assetStatus[assetKey(contentId) or tostring(contentId)] = status
					end)
				end)
				if not okCall then
					callErr = tostring(err)
				end
				done = true
			end)
			local t0 = os.clock()
			while not done and os.clock() - t0 < SAVE.AssetBatchTimeout and not run.cancelled do
				task.wait()
			end
			for _, it in ipairs(pending) do
				local status = V.assetStatus[it.asset.key]
				if status == nil and run.cancelled then
					-- cancelled before an answer: leave it UNCHECKED rather than inventing a result
				elseif status == nil and callErr then
					settle(it, "warn", "PreloadAsync raised an error: " .. callErr, "tool")
				else
					settleFromStatus(it, status)
				end
			end
		end

		local function assetLoop()
			while not run.cancelled do
				local batch = {}
				while #batch < SAVE.AssetBatch do
					ai = ai + 1
					local it = aq[ai]
					if not it then
						break
					end
					local known = V.assetStatus[it.asset.key]
					if known ~= nil then
						settleFromStatus(it, known) -- already answered by an earlier batch's callback
					else
						batch[#batch + 1] = it
					end
				end
				if #batch == 0 then
					break
				end
				local ok, err = pcall(assetBatch, batch)
				if not ok then
					for _, it in ipairs(batch) do
						if not it.state then
							settle(it, "warn", "asset batch crashed: " .. tostring(err), "tool")
						end
					end
				end
			end
		end
		local function assetWorker()
			local ok, err = pcall(assetLoop)
			if not ok then
				workerFailed(err)
			end
			aActive = aActive - 1
		end
		for _ = 1, math.min(SAVE.AssetWorkers, math.ceil(#aq / SAVE.AssetBatch)) do
			aActive = aActive + 1
			task.spawn(assetWorker)
		end
		while aActive > 0 do
			tick(true)
			task.wait(0.1)
		end
	end

	-- environment audits (read the results above)
	for _, it in ipairs(envItems) do
		if run.cancelled then
			break
		end
		local ok, state, note, kind = pcall(it.fn)
		if not ok then
			state, note, kind = "bad", "audit crashed: " .. tostring(state), "tool"
		end
		recordResult(V, it, state, note, kind)
		tick(false)
		task.wait()
	end
	if scan.assetsTruncated then
		V.info[#V.info + 1] = "asset list hit SAVE.MaxAssets; later assets were not checked"
	end
	if V.serverReadable > 0 then
		V.info[#V.info + 1] = V.serverReadable .. " script(s) looked server-side but their bytecode is readable here, so they were checked like normal scripts"
	end
	V.platformNotes = {
		V.serverScripts .. " server-side Script(s) have no source on clients; ServerStorage / ServerScriptService are empty on clients",
		#V.failedAssets .. " asset reference(s) failed to load on this client (cannot be recovered)",
	}

	-- completeness is computed from what actually happened, never assumed
	V.cancelled = run.cancelled and run.reason or nil
	V.unchecked = V.total - V.done
	V.complete = (not run.cancelled) and V.unchecked == 0
	tick(true)
	return V
end

-- ─── Studio helper + sidecar files ────────────────────────
local function serialize(v, depth)
	depth = depth or 0
	local t = type(v)
	if t == "string" then
		return string.format("%q", v)
	elseif t == "number" then
		if v ~= v or v == math.huge or v == -math.huge then
			return "0"
		end
		return tostring(v)
	elseif t == "boolean" then
		return tostring(v)
	elseif t == "table" then
		local pad = string.rep("\t", depth + 1)
		local out = {}
		if #v > 0 or next(v) == nil then
			for i = 1, #v do
				out[#out + 1] = pad .. serialize(v[i], depth + 1) .. ","
			end
		else
			local keys = {}
			for k in pairs(v) do
				keys[#keys + 1] = tostring(k)
			end
			table.sort(keys)
			for _, k in ipairs(keys) do
				out[#out + 1] = pad .. "[" .. string.format("%q", k) .. "] = " .. serialize(v[k], depth + 1) .. ","
			end
		end
		return "{\n" .. table.concat(out, "\n") .. "\n" .. string.rep("\t", depth) .. "}"
	end
	return "nil"
end

local HELPER_TEMPLATE = [==[
--[[ FW Studio helper for "__PLACE__"   (generated __DATE__)
	Run this in Roblox Studio's command bar on the COPY of the place.   ** UNTESTED IN STUDIO **
	DRY RUN by default: it only PRINTS what it would change. Nothing is deleted, ever.
	To apply: set APPLY = true AND switch on only the FIX.* entries you want. Changes are recorded
	with ChangeHistoryService, so Ctrl+Z undoes them.
	Every target is resolved without guessing (names may contain dots; duplicate names are never
	picked arbitrarily) and validated again right before it is modified; anything that does not
	validate is skipped and reported, never touched.
	What it cannot do: server-side scripts, ServerStorage / ServerScriptService content and private
	assets never reach a client, so nothing here can restore them.
]]
local APPLY = false
local FIX = {
	CharacterAutoLoads = false, -- Players.CharacterAutoLoads = true (the original's server spawner is not in the copy)
	AddSpawn = false,           -- add a SpawnLocation where your character stood when the copy was made
	StarterPlayer = false,      -- restore StarterPlayer properties that differ from the original
	Chat = false,               -- restore ChatVersion / LoadDefaultChat (+ default channel flags) to the original values
	Camera = false,             -- set Workspace Camera objects to CameraType.Custom (old type kept in an attribute)
	CollisionFidelity = false,  -- restore the non-default CollisionFidelity values recorded from the original
	SelectFailedAssets = false, -- select instances whose assets failed to load (changes nothing)
}
local SNAP = __SNAPSHOT__

local ChangeHistoryService = game:GetService("ChangeHistoryService")
local Selection = game:GetService("Selection")
local MAX_PRINT = 60
local printed = 0

local function say(line)
	printed += 1
	if printed <= MAX_PRINT then
		print(line)
	elseif printed == MAX_PRINT + 1 then
		print("... further lines suppressed; totals are in the summary")
	end
end
local function same(a, b)
	if type(a) == "number" and type(b) == "number" then
		return math.abs(a - b) < 1e-6
	end
	return tostring(a) == tostring(b)
end
local function enumFromString(s)
	local a, b = tostring(s):match("^Enum%.(%w+)%.(%w+)$")
	if not a then
		return nil
	end
	local ok, item = pcall(function()
		return Enum[a][b]
	end)
	return ok and item or nil
end
local function svc(name)
	local ok, s = pcall(game.GetService, game, name)
	return ok and s or nil
end

-- ── paths: arrays of names, so dots in names are harmless; duplicates are never guessed ──
local nameIndex = setmetatable({}, { __mode = "k" })
local function childrenNamed(parent, name)
	local idx = nameIndex[parent]
	if not idx then
		idx = {}
		for _, c in ipairs(parent:GetChildren()) do
			local list = idx[c.Name]
			if not list then
				list = {}
				idx[c.Name] = list
			end
			list[#list + 1] = c
		end
		nameIndex[parent] = idx
	end
	return idx[name] or {}
end
local function resolve(segments, expectedClass)
	if type(segments) ~= "table" or #segments == 0 then
		return nil, "empty path"
	end
	local cur = game
	for i, name in ipairs(segments) do
		local matches = childrenNamed(cur, name)
		if #matches > 1 and i == #segments and expectedClass then
			local before, filtered = #matches, {}
			for _, m in ipairs(matches) do
				if m.ClassName == expectedClass then
					filtered[#filtered + 1] = m
				end
			end
			if #filtered == 0 then
				return nil, string.format("class mismatch: %d sibling(s) named '%s', none is a %s", before, name, expectedClass)
			end
			matches = filtered
		end
		if #matches == 0 then
			return nil, "not found: " .. table.concat(segments, " > ", 1, i)
		end
		if #matches > 1 then
			return nil, string.format("ambiguous: %d siblings named '%s' under %s", #matches, name, table.concat(segments, " > ", 1, i))
		end
		cur = matches[1]
	end
	if expectedClass and cur.ClassName ~= expectedClass then
		return nil, string.format("class mismatch: found %s, expected %s", cur.ClassName, expectedClass)
	end
	return cur
end

-- checked for every target before it is modified (and again immediately before the write)
local function validTarget(inst, expectedClass, prop)
	if typeof(inst) ~= "Instance" then
		return false, "not an Instance"
	end
	if inst.Parent == nil or not inst:IsDescendantOf(game) then
		return false, "no longer in the DataModel"
	end
	if expectedClass and inst.ClassName ~= expectedClass then
		return false, "class is " .. inst.ClassName .. ", expected " .. expectedClass
	end
	if prop then
		local ok = pcall(function()
			return inst[prop]
		end)
		if not ok then
			return false, "property '" .. prop .. "' is not readable"
		end
	end
	return true
end

-- ── phase 1: plan (nothing is modified here) ──
local ops, unresolved = {}, {}
local function plan(label, enabled, current, target, apply, check)
	if same(current, target) then
		return
	end
	ops[#ops + 1] = { label = label, enabled = enabled, current = current, target = target, apply = apply, check = check }
end
local function unresolvedPath(what, reason)
	unresolved[#unresolved + 1] = what .. ": " .. tostring(reason)
end

local Players = svc("Players")
if Players and SNAP.players and SNAP.players.CharacterAutoLoads ~= nil then
	local ok, cur = pcall(function()
		return Players.CharacterAutoLoads
	end)
	if ok then
		plan("Players.CharacterAutoLoads", FIX.CharacterAutoLoads, cur, true, function()
			Players.CharacterAutoLoads = true
		end, function()
			return validTarget(Players, "Players", "CharacterAutoLoads")
		end)
	end
end
if SNAP.character and SNAP.character.pos and (SNAP.spawns or 0) == 0 and not workspace:FindFirstChildWhichIsA("SpawnLocation", true) then
	local p = SNAP.character.pos
	ops[#ops + 1] = {
		label = string.format("add SpawnLocation FW_Spawn near (%.1f, %.1f, %.1f)", p[1], p[2], p[3]),
		enabled = FIX.AddSpawn, spawn = true,
		apply = function()
			local s = Instance.new("SpawnLocation")
			s.Name = "FW_Spawn"
			s.Anchored = true
			s.CanCollide = false
			s.Neutral = true
			s.Transparency = 1
			s.Size = Vector3.new(6, 1, 6)
			s.Position = Vector3.new(p[1], p[2] - 3, p[3])
			s.Parent = workspace
		end,
		check = function()
			local ok, why = validTarget(workspace, "Workspace")
			if not ok then
				return false, why
			end
			if workspace:FindFirstChildWhichIsA("SpawnLocation", true) then
				return false, "a SpawnLocation exists now"
			end
			return true
		end,
	}
end

local SP = svc("StarterPlayer")
if SP and SNAP.starterPlayer then
	for prop, want in pairs(SNAP.starterPlayer) do
		local ok, cur = pcall(function()
			return SP[prop]
		end)
		if ok then
			local target = enumFromString(want)
			if target == nil then
				target = want
			end
			plan("StarterPlayer." .. prop, FIX.StarterPlayer, cur, target, function()
				SP[prop] = target
			end, function()
				return validTarget(SP, "StarterPlayer", prop)
			end)
		end
	end
end

-- chat: restores the original values; never deletes or edits chat objects
local TCS, Chat = svc("TextChatService"), svc("Chat")
if SNAP.chat then
	if TCS then
		for _, prop in ipairs({ "ChatVersion", "CreateDefaultTextChannels", "CreateDefaultCommands" }) do
			local want = SNAP.chat[prop]
			if want ~= nil then
				local ok, cur = pcall(function()
					return TCS[prop]
				end)
				if ok then
					local target = enumFromString(want)
					if target == nil then
						target = want
					end
					plan("TextChatService." .. prop, FIX.Chat, cur, target, function()
						TCS[prop] = target
					end, function()
						return validTarget(TCS, "TextChatService", prop)
					end)
				end
			end
		end
	end
	if Chat and SNAP.chat.LoadDefaultChat ~= nil then
		local ok, cur = pcall(function()
			return Chat.LoadDefaultChat
		end)
		if ok then
			plan("Chat.LoadDefaultChat", FIX.Chat, cur, SNAP.chat.LoadDefaultChat, function()
				Chat.LoadDefaultChat = SNAP.chat.LoadDefaultChat
			end, function()
				return validTarget(Chat, "Chat", "LoadDefaultChat")
			end)
		end
	end
end

for _, cam in ipairs(workspace:GetChildren()) do
	if cam.ClassName == "Camera" then
		local ok, cur = pcall(function()
			return cam.CameraType
		end)
		if ok then
			plan("Workspace." .. cam.Name .. ".CameraType (original was " .. tostring(SNAP.camera and SNAP.camera.type) .. ")", FIX.Camera, cur, Enum.CameraType.Custom, function()
				cam:SetAttribute("FW_OriginalCameraType", tostring(cur))
				cam.CameraType = Enum.CameraType.Custom
			end, function()
				return validTarget(cam, "Camera", "CameraType")
			end)
		end
	end
end

local unparsed = 0
for _, rec in ipairs(SNAP.fidelity or {}) do
	local inst, why = resolve(rec.segments, rec.class)
	if not inst then
		unresolvedPath(tostring(rec.path), why)
	else
		local ok, cur = pcall(function()
			return inst.CollisionFidelity
		end)
		local target = enumFromString(rec.value)
		if ok and target then
			plan(tostring(rec.path) .. ".CollisionFidelity", FIX.CollisionFidelity, cur, target, function()
				inst.CollisionFidelity = target
			end, function()
				return validTarget(inst, rec.class, "CollisionFidelity")
			end)
		else
			unparsed += 1
		end
	end
end

-- ── phase 2: validate and report every planned change ──
local applied, failed, skippedInvalid = 0, 0, 0
local anyLive = false
for _, op in ipairs(ops) do
	local valid, why = true, nil
	if op.check then
		valid, why = op.check()
	end
	op.valid = valid
	if not valid then
		skippedInvalid += 1
		say(string.format("[SKIP] %s: %s (not modified)", op.label, tostring(why)))
	else
		local live = APPLY and op.enabled
		anyLive = anyLive or live
		if op.spawn then
			say(string.format("[%s] %s%s", live and "APPLY" or "WOULD", op.label, op.enabled and "" or "   (switch the FIX.* entry on to include)"))
		else
			say(string.format("[%s] %s: %s -> %s%s", live and "APPLY" or "WOULD", op.label, tostring(op.current), tostring(op.target), op.enabled and "" or "   (switch the FIX.* entry on to include)"))
		end
	end
end

-- ── phase 3: apply (re-validating each target immediately before writing it) ──
if APPLY and anyLive then
	pcall(function()
		ChangeHistoryService:SetWaypoint("FW helper: before")
	end)
	for _, op in ipairs(ops) do
		if op.enabled and op.valid then
			local valid, why = true, nil
			if op.check then
				valid, why = op.check()
			end
			if not valid then
				skippedInvalid += 1
				say(string.format("[SKIP] %s: %s (changed since planning; not modified)", op.label, tostring(why)))
			else
				local ok, err = pcall(op.apply)
				if ok then
					applied += 1
				else
					failed += 1
					say("   failed: " .. op.label .. ": " .. tostring(err))
				end
			end
		end
	end
	pcall(function()
		ChangeHistoryService:SetWaypoint("FW helper: after")
	end)
end

-- failed assets (selection only, resolved with the same strict rules)
if SNAP.failedAssets and #SNAP.failedAssets > 0 then
	if FIX.SelectFailedAssets then
		local list = {}
		for _, rec in ipairs(SNAP.failedAssets) do
			local inst, why = resolve(rec.segments, rec.class)
			if inst then
				list[#list + 1] = inst
			else
				unresolvedPath(tostring(rec.path), why)
			end
		end
		Selection:Set(list)
		say(string.format("[SELECT] %d instance(s) with failed assets selected (nothing was changed)", #list))
	else
		say(string.format("[INFO] %d asset reference(s) failed to load in the original; set FIX.SelectFailedAssets = true to select them", #SNAP.failedAssets))
	end
end

if SNAP.complete == false then
	print(string.format("[WARNING] the copy check that produced this snapshot was INCOMPLETE (%s of %s items), so it may be missing data", tostring(SNAP.checked), tostring(SNAP.total)))
end
for i = 1, math.min(#unresolved, 10) do
	print("[UNRESOLVED] " .. unresolved[i] .. " (not modified)")
end
if #unresolved > 10 then
	print(string.format("[UNRESOLVED] ... and %d more", #unresolved - 10))
end
for _, note in ipairs(SNAP.platformNotes or {}) do
	print("[PLATFORM LIMIT] " .. note)
end
print("Studio test modes: Run (F8) never spawns a character; Play (F5) does; server-side scripts are absent in every mode.")
print(string.format("FW helper summary: planned %d, applied %d, failed %d, skipped (invalid target) %d, unresolved paths %d, unparsable records %d (APPLY=%s)", #ops, applied, failed, skippedInvalid, #unresolved, unparsed, tostring(APPLY)))
]==]

local function buildStudioHelper(V, scan, placeName)
	local snap = V.snap
	snap.place = { name = placeName, placeId = game.PlaceId, savedAt = os.date("%Y-%m-%d %H:%M:%S") }
	snap.fidelity = scan.fidelity
	snap.failedAssets = V.failedAssets
	snap.platformNotes = V.platformNotes
	snap.complete = V.complete
	snap.checked = V.done
	snap.total = V.total
	local text = HELPER_TEMPLATE
	text = text:gsub("__PLACE__", function()
		return (placeName:gsub("[^%w_%-]", "_"))
	end)
	text = text:gsub("__DATE__", function()
		return snap.place.savedAt
	end)
	text = text:gsub("__SNAPSHOT__", function()
		return serialize(snap)
	end)
	return text
end

local function writeSidecar(name, text)
	if typeof(writefile) ~= "function" then
		return nil
	end
	if pcall(writefile, name, text) then
		return name
	end
	return nil
end

local KIND_TITLE = {
	platform = "ROBLOX PLATFORM LIMITS — Roblox does not give clients this data. Not a copy error; not recoverable from the client.",
	config = "CONFIG / STATE RISKS — settings or live state that commonly differ in a copy. The Studio helper can align many of them.",
	tool = "TOOL / EXECUTOR PROBLEMS — my check or your executor could not read these. Could be a bug on our side: worth investigating.",
}

local function buildReport(V, scan, placeName)
	local L = {}
	local function add(s)
		L[#L + 1] = s
	end
	add(string.format("FW copy report — %s — PlaceId %s — %s", placeName, tostring(game.PlaceId), os.date("%Y-%m-%d %H:%M:%S")))
	if V.complete then
		add(string.format("STATUS: COMPLETE — all %d items were checked.", V.total))
	else
		local why = {}
		if V.cancelled then
			why[#why + 1] = "cancelled: " .. tostring(V.cancelled)
		end
		if V.workerErrors > 0 then
			why[#why + 1] = V.workerErrors .. " worker(s) crashed (first: " .. tostring(V.firstWorkerError) .. ")"
		end
		if #why == 0 then
			why[#why + 1] = "some items were never reached"
		end
		add(string.format("STATUS: INCOMPLETE — %d of %d items checked, %d NOT checked (%s). Do not treat this report as the full picture.", V.done, V.total, V.unchecked, table.concat(why, "; ")))
	end
	add("")
	add("✓ means: readable on this client right before saving. It does not prove the saver wrote the item;")
	add("the saver reports nothing per item. Every problem is tagged with where the blame lies:")
	add("  platform = Roblox limitation · config = setting that often differs in a copy · tool = my check / executor")
	add("")
	add(string.format("Totals: %s %d   %s %d   %s %d   of %d checked", SAVE.Mark.ok, V.ok, SAVE.Mark.warn, V.warn, SAVE.Mark.bad, V.bad, V.total))
	for _, cat in ipairs(CAT_ORDER) do
		local pc = V.perCat[cat]
		if pc then
			add(string.format("  %-60s %s %d  %s %d  %s %d", CAT_NAME[cat], SAVE.Mark.ok, pc.ok, SAVE.Mark.warn, pc.warn, SAVE.Mark.bad, pc.bad))
		end
	end
	local okS, streaming = pcall(function()
		return workspace.StreamingEnabled
	end)
	if okS and streaming then
		add("")
		add("StreamingEnabled is ON: only parts streamed in on this client exist, so empty folders below may be streamed out.")
	end
	if V.skippedScripts then
		add("Script check was skipped (SAVE.VerifyScripts = false).")
	end
	if scan.itemsTruncated then
		add("Item list hit SAVE.MaxItems; later items were not checked.")
	end
	for _, line in ipairs(V.info) do
		add("Info: " .. line)
	end

	for _, kind in ipairs({ "platform", "config", "tool" }) do
		-- group by (state, category, reason): hundreds of identical findings collapse into one entry,
		-- and small distinct groups are listed first so they can never be drowned out
		local groups, order, count = {}, {}, 0
		for _, it in ipairs(V.problems) do
			if it.kind == kind then
				count = count + 1
				local key = it.state .. "|" .. it.cat .. "|" .. tostring(it.note)
				local g = groups[key]
				if not g then
					g = { state = it.state, cat = it.cat, note = it.note or "", items = {} }
					groups[key] = g
					order[#order + 1] = g
				end
				g.items[#g.items + 1] = it
			end
		end
		if count > 0 then
			table.sort(order, function(a, b)
				if a.state ~= b.state then
					return a.state == "bad"
				end
				if #a.items ~= #b.items then
					return #a.items < #b.items
				end
				return a.note < b.note
			end)
			add("")
			add(string.format("== %s (%d) ==", KIND_TITLE[kind], count))
			local lines = 0
			for _, g in ipairs(order) do
				if lines >= 400 then
					add("  … further groups omitted")
					break
				end
				table.sort(g.items, function(x, y)
					return tostring(x.path) < tostring(y.path)
				end)
				if #g.items <= SAVE.ReportGroupShow then
					for _, it in ipairs(g.items) do
						add(string.format("  %s [%s] %s — %s", SAVE.Mark[g.state], CAT_LABEL[g.cat], it.path or "?", g.note))
						lines = lines + 1
					end
				else
					add(string.format("  %s [%s] %d items — %s", SAVE.Mark[g.state], CAT_LABEL[g.cat], #g.items, g.note))
					for i = 1, 3 do
						add("        e.g. " .. tostring(g.items[i].path))
					end
					lines = lines + 4
				end
			end
		end
	end

	add("")
	add("== WHAT THIS TOOL DID / DID NOT DO ==")
	add("  Server scripts / ServerStorage / ServerScriptService: [DETECTED ONLY] impossible from a client; their absence is not a copy error.")
	add("  Private or unavailable assets:                        [DETECTED ONLY] listed in the report and FW_FailedAssets_*.txt; not recoverable.")
	if V.staging then
		add(string.format("  Runtime-only UIs (PlayerGui, not in StarterGui):      [MITIGATED AT SAVE, UNVERIFIED IN FILE] staged %d clone(s) into StarterGui, removed afterwards; %d skipped.", #V.staging.staged, #V.staging.skipped))
	else
		add("  Runtime-only UIs (PlayerGui, not in StarterGui):      [NONE FOUND or staging off]")
	end
	add("  Character spawning / StarterPlayer / chat / camera / CollisionFidelity: [DETECTED; HELPER AVAILABLE, UNTESTED IN STUDIO] see FW_StudioHelper_*.lua (dry-run by default, deletes nothing).")
	add("  Union / MeshPart geometry:                            [DETECTED ONLY] shape data is hidden engine data; nothing here can rebuild it.")
	add("  Nothing above is claimed fixed until you open the saved place in Studio and confirm it.")
	add("  Studio test modes: Run (F8) never spawns a character; Play (F5) does. Server-side scripts are absent in every mode.")
	return table.concat(L, "\n")
end

-- "X is not a valid member" → drop X from options (case-insensitive). Returns dropped key or nil.
local function stripRejectedKey(options, err)
	local name = tostring(err):match("([%w_]+) is not a valid member")
	if not name then
		return nil
	end
	local lname = name:lower()
	for k in pairs(options) do
		if tostring(k):lower() == lname then
			options[k] = nil
			return tostring(k)
		end
	end
	return nil
end

local function callSaver(saver, isNative, options, placeName)
	local dropped = {}
	local budget = 2
	for _ in pairs(options) do
		budget = budget + 1
	end
	local okSave, result
	for _ = 1, budget do
		okSave, result = pcall(saver, options)
		if okSave then
			break
		end
		local key = stripRejectedKey(options, result)
		if not key then
			break
		end
		table.insert(dropped, key)
	end
	if not okSave and isNative then
		-- native signature is unknown on this executor: same fallbacks as the original file
		okSave, result = pcall(saver, placeName)
		if not okSave then
			okSave, result = pcall(saver)
		end
	end
	return okSave, result, dropped
end

local function locateOutput(result, placeName)
	if typeof(isfile) ~= "function" then
		return nil, false
	end
	local candidates = {}
	if type(result) == "string" and #result > 0 then
		table.insert(candidates, result)
	end
	-- ASSUMPTION (from the original file's message): saver writes <FilePath>.rbxlx in the executor workspace
	table.insert(candidates, placeName .. ".rbxlx")
	table.insert(candidates, placeName)
	for _, p in ipairs(candidates) do
		local ok, has = pcall(isfile, p)
		if ok and has then
			return p, true
		end
	end
	return nil, true
end

local function savePipeline()
	local S = SAVE.Stage
	local run = newRun()
	activeRun = run
	setProgress(1, "checking executor functions…", CFG.Accent, true)
	reportCaps()

	-- 1. load saver (sanity + SHA-256 + pin check happen BEFORE any downloaded code runs)
	setProgress(2, "loading + verifying saver…", CFG.Accent, true)
	local saver, label, isNative, integrity = resolveSaver()
	if not saver then
		setProgress(barState.pct, "save failed: " .. tostring(label), SAVE.Red, true)
		warn("[FW] Save Place:", label)
		return
	end
	setProgress(S.LoadEnd, "saver: " .. label, CFG.Accent, true)
	runLog("saver ready: " .. label)

	-- 3D rendering off = far less lag; the ORIGINAL state is remembered and restored exactly
	disableRenderingForSave()

	local placeName = (game.Name ~= "" and game.Name or "Place") .. "_" .. tostring(game.PlaceId)
	placeName = placeName:gsub("[^%w_%-]", "_")

	-- 2. scan (sliced)
	local scan = scanTree(function(count, pending)
		local frac = count / (count + pending)
		setProgress(S.LoadEnd + (S.ScanEnd - S.LoadEnd) * frac, string.format("scanning… %d instances", count))
	end, run)
	if run.cancelled then
		setProgress(barState.pct, "cancelled during the scan: " .. tostring(run.reason) .. " — nothing was saved", SAVE.Amber, true)
		warn("[FW] Save Place cancelled during the scan:", run.reason)
		return
	end
	setProgress(
		S.ScanEnd,
		string.format("scanned %d instances (%d scripts, %d assets, %d items to check)", scan.count, scan.scripts, #scan.assetList, #scan.items),
		CFG.Accent,
		true
	)
	runLog(string.format("scan done: %d instances", scan.count))
	task.wait(0.2)

	-- 3. copy check (second bar). May stage runtime-only UIs as clones in StarterGui.
	local V = runVerify(scan, S, run)
	copyReport = buildReport(V, scan, placeName)
	local files = {}
	local function sidecar(name, text)
		local written = writeSidecar(name, text)
		if written then
			files[#files + 1] = written
		end
	end
	sidecar("FW_CopyReport_" .. placeName .. ".txt", copyReport)
	sidecar("FW_StudioHelper_" .. placeName .. ".lua", buildStudioHelper(V, scan, placeName))
	if #V.failedAssets > 0 then
		local lines = { "assetId\tproperty\tclass\tinstance" }
		for _, a in ipairs(V.failedAssets) do
			lines[#lines + 1] = string.format("%s\t%s\t%s\t%s", a.key, a.prop, a.class, a.path)
		end
		sidecar("FW_FailedAssets_" .. placeName .. ".txt", table.concat(lines, "\n"))
	end
	if run.cancelled then
		unstageRuntimeGuis()
		local msg = string.format("cancelled: %s — copy check INCOMPLETE (%d of %d items), nothing was saved%s", tostring(run.reason), V.done, V.total, #files > 0 and (" · report: " .. files[1]) or "")
		setProgress(barState.pct, msg, SAVE.Amber, true)
		warn("[FW] Save Place:", msg)
		return
	end
	setProgress(S.VerifyEnd, string.format("copy check %s: %s%d %s%d %s%d", V.complete and "done" or "INCOMPLETE", SAVE.Mark.ok, V.ok, SAVE.Mark.warn, V.warn, SAVE.Mark.bad, V.bad), CFG.Accent, true)
	runLog(string.format("copy check %s (%d of %d items)", V.complete and "complete" or "INCOMPLETE", V.done, V.total))
	task.wait(0.2)

	-- 4. saver call (opaque) with an estimated bar
	local options = { FilePath = placeName }
	for k, v in pairs(SAVE.SaverOptions) do
		options[k] = v
	end

	local writing = true
	local t0 = os.clock()
	local tau = math.max(SAVE.EstMinTau, scan.count * SAVE.EstSecondsPerInstance)
	task.spawn(function()
		while writing and saveBusy do
			local t = os.clock() - t0
			local p = S.VerifyEnd + (S.WriteEstEnd - S.VerifyEnd) * (1 - math.exp(-t / tau))
			setProgress(p, string.format("writing file · est. progress (saver reports none) · %ds", math.floor(t)), CFG.Accent, true)
			task.wait(0.25)
		end
	end)

	local okSave, result, dropped = callSaver(saver, isNative, options, placeName)
	writing = false
	local unstaged = unstageRuntimeGuis() -- single cleanup path: success or failure

	if not okSave then
		setProgress(barState.pct, "save error: " .. tostring(result), SAVE.Red, true)
		warn("[FW] Save Place error:", result)
		return
	end

	-- 5. verify file + finish
	local path, couldCheck = locateOutput(result, placeName)
	local notes = {}
	table.insert(notes, string.format("copy check %s %s%d %s%d %s%d — Report button", V.complete and "complete" or string.format("INCOMPLETE (%d/%d)", V.done, V.total), SAVE.Mark.ok, V.ok, SAVE.Mark.warn, V.warn, SAVE.Mark.bad, V.bad))
	if integrity then
		table.insert(notes, "saver: " .. integrity)
	end
	if #files > 0 then
		table.insert(notes, "files: " .. table.concat(files, ", "))
	end
	if unstaged > 0 then
		table.insert(notes, string.format("staged %d UI clone(s) removed again", unstaged))
	end
	if #dropped > 0 then
		table.insert(notes, "dropped unsupported options: " .. table.concat(dropped, ", "))
	end
	if scan.truncated then
		table.insert(notes, "scan hit MaxInstances")
	end
	local okStream, streaming = pcall(function()
		return workspace.StreamingEnabled
	end)
	if okStream and streaming then
		table.insert(notes, "StreamingEnabled: only parts loaded on your client are in the file")
	end
	local suffix = " · " .. table.concat(notes, " · ")
	-- amber for real check failures or an incomplete check; warnings (platform limits, config notes) are in the report
	local doneColor = (V.bad > 0 or not V.complete) and SAVE.Amber or SAVE.Green

	if path then
		local msg = "100% ready for Studio → " .. path .. suffix
		setProgress(100, msg, doneColor, true)
		print("[FW] Save Place:", msg)
	elseif couldCheck then
		local msg = "saver returned OK but no file found — check executor workspace folder" .. suffix
		setProgress(99, msg, SAVE.Amber, true)
		warn("[FW] Save Place:", msg)
	else
		local msg = "100% saver returned OK (file not verifiable: no isfile)" .. suffix
		setProgress(100, msg, doneColor, true)
		print("[FW] Save Place:", msg)
	end
end

local function runSavePlace()
	if saveBusy then
		Status.Text = "save already running…"
		return
	end
	saveBusy = true
	barState.pct = 0
	barState.lastUi = 0
	BarTrack.Visible = true
	BarFill.BackgroundColor3 = CFG.Accent
	resetItemsUi()
	setBottomBusy(true)
	SaveBtn.Text = "Saving…"
	SaveBtn.BackgroundColor3 = Color3.fromRGB(90, 90, 50)

	task.spawn(function()
		local ok, err = pcall(savePipeline)
		activeRun = nil
		unstageRuntimeGuis() -- idempotent: guarantees staged clones never outlive a failed run
		restoreRendering() -- idempotent: restores the ORIGINAL rendering state exactly once
		if not ok then
			setProgress(barState.pct, "save crashed (caught): " .. tostring(err), SAVE.Red, true)
			warn("[FW] Save Place pipeline error:", err)
		end
		SaveBtn.Text = "Save Place"
		SaveBtn.BackgroundColor3 = CFG.SaveGreen
		saveBusy = false
	end)
end

SaveBtn.MouseButton1Click:Connect(runSavePlace)

-- ─── tree engine (virtualized) ────────────────────────────
-- note(): status line that never overwrites live Save Place progress
local function note(text)
	if not saveBusy then
		Status.Text = text
	end
end

local T = {
	mode = "tree", -- "tree" | "filter"
	flat = {},
	expanded = {},
	selected = nil,
	kidCache = setmetatable({}, { __mode = "k" }),
	infoCache = setmetatable({}, { __mode = "k" }),
	pool = {},
	rowData = {},
	lastFirst = -1,
	filterGen = 0,
}

local function classInfo(inst)
	local cached = T.infoCache[inst]
	if cached then
		return cached[1], cached[2]
	end
	local letter, color = "O", CFG.Dim
	pcall(function()
		if inst.Parent == game then
			letter, color = "SV", CFG.ServiceColor
		elseif inst:IsA("LuaSourceContainer") then
			letter, color = "SC", CFG.ScriptColor
		elseif inst:IsA("RemoteEvent") or inst:IsA("RemoteFunction") or inst:IsA("BindableEvent") or inst:IsA("BindableFunction") then
			letter, color = "R", CFG.RemoteColor
		elseif inst:IsA("Model") then
			letter, color = "M", CFG.ModelColor
		elseif inst:IsA("Folder") or inst:IsA("Configuration") then
			letter, color = "F", CFG.FolderColor
		elseif inst:IsA("BasePart") then
			letter, color = "P", CFG.PartColor
		elseif inst:IsA("GuiObject") or inst:IsA("LayerCollector") then
			letter, color = "UI", CFG.GuiColor
		elseif inst:IsA("ValueBase") then
			letter, color = "V", CFG.ValueColor
		end
	end)
	T.infoCache[inst] = { letter, color }
	return letter, color
end

-- children sorted scripts-first then by name; cached until Refresh
local function sortedKids(inst)
	local cached = T.kidCache[inst]
	if cached then
		return cached
	end
	local ok, kids = pcall(inst.GetChildren, inst)
	if not ok then
		kids = {}
	end
	local keyed = table.create(#kids)
	for i, k in ipairs(kids) do
		keyed[i] = { inst = k, s = isScript(k), n = safeName(k):lower(), i = i }
	end
	table.sort(keyed, function(a, b)
		if a.s ~= b.s then
			return a.s
		end
		if a.n ~= b.n then
			return a.n < b.n
		end
		return a.i < b.i
	end)
	local out = table.create(#keyed)
	for i, e in ipairs(keyed) do
		out[i] = e.inst
	end
	T.kidCache[inst] = out
	return out
end

local function buildTreeFlat()
	local list = {}
	local function append(inst, depth)
		if #list >= CFG.MaxRows then
			return
		end
		list[#list + 1] = { inst = inst, depth = depth }
		if T.expanded[inst] then
			for _, c in ipairs(sortedKids(inst)) do
				append(c, depth + 1)
				if #list >= CFG.MaxRows then
					return
				end
			end
		end
	end

	local listed = {}
	for _, name in ipairs(ROOTS) do
		listed[name] = true
		local ok, svc = pcall(game.FindFirstChild, game, name)
		if ok and svc then
			append(svc, 0)
		end
	end
	local okC, top = pcall(game.GetChildren, game)
	if okC then
		for _, child in ipairs(top) do
			if not listed[safeName(child)] then
				append(child, 0)
			end
		end
	end
	return list
end

local function paintRow(row)
	local d = T.rowData[row]
	local sel = d.entry ~= nil and d.entry.inst == T.selected
	if sel then
		row.BackgroundColor3 = CFG.RowSel
		row.BackgroundTransparency = 0
	elseif d.hover and d.entry then
		row.BackgroundColor3 = CFG.RowHover
		row.BackgroundTransparency = 0
	else
		row.BackgroundTransparency = 1
	end
	d.bar.Visible = sel
end

local function paintAll()
	for _, row in ipairs(T.pool) do
		paintRow(row)
	end
end

local function bindRow(row, entry, idx)
	local d = T.rowData[row]
	d.entry = entry
	row.Visible = true
	row.Position = UDim2.fromOffset(0, (idx - 1) * CFG.RowH)

	local inst = entry.inst
	local letter, color = classInfo(inst)
	local okC, class = pcall(function()
		return inst.ClassName
	end)
	class = okC and class or "?"

	local base = 4
	if T.mode == "tree" then
		base = entry.depth * CFG.Indent + 4
		if entry.hasKids == nil then
			local ok, first = pcall(inst.FindFirstChildWhichIsA, inst, "Instance")
			entry.hasKids = ok and first ~= nil
		end
		d.arrow.Visible = entry.hasKids
		d.arrow.Text = T.expanded[inst] and "▼" or "▶"
		d.arrow.Position = UDim2.fromOffset(base, 0)
		base = base + 18
	else
		entry.hasKids = false
		d.arrow.Visible = false
	end

	d.badge.Position = UDim2.fromOffset(base, 4)
	d.badge.BackgroundColor3 = color
	d.badge.Text = letter
	d.label.Position = UDim2.fromOffset(base + 26, 0)
	d.label.Size = UDim2.new(1, -(base + 32), 1, 0)
	local tinted = (letter == "SV" or letter == "SC" or letter == "R" or letter == "M" or letter == "F")
	d.label.TextColor3 = tinted and color or CFG.Text
	d.label.Text = escapeRich(safeName(inst)) .. '  <font color="#' .. CFG.DimHex .. '">' .. escapeRich(class) .. "</font>"
	paintRow(row)
end

local function renderRows(force)
	local first = math.max(1, math.floor(TreeScroll.CanvasPosition.Y / CFG.RowH) + 1)
	if not force and first == T.lastFirst then
		return
	end
	T.lastFirst = first
	local flat = T.flat
	for i, row in ipairs(T.pool) do
		local entry = flat[first + i - 1]
		if entry then
			bindRow(row, entry, first + i - 1)
		else
			row.Visible = false
			T.rowData[row].entry = nil
		end
	end
	EmptyLabel.Visible = #flat == 0
end

local function setFlat(list)
	T.flat = list
	TreeScroll.CanvasSize = UDim2.fromOffset(0, #list * CFG.RowH)
	renderRows(true)
end

local function rebuildTree()
	setFlat(buildTreeFlat())
end

-- viewer ------------------------------------------------------
local currentDump, currentPath = "", ""
local dumpToken = 0
local viewerPlaced = false

local function showInViewer(title, sub, text, letter, color, path)
	currentDump = text
	currentPath = path or ""
	if #text > CFG.MaxView then
		CodeBox.Text = utf8Cut(text, CFG.MaxView)
			.. string.format("\n\n-- … viewer truncated (%d of %d chars). Copy copies the full text.", CFG.MaxView, #text)
	else
		CodeBox.Text = text
	end
	CodeScroll.CanvasPosition = Vector2.new(0, 0)
	VBadge.Text = letter
	VBadge.BackgroundColor3 = color
	VTitle.Text = title
	VSub.Text = sub or ""
	if not viewerPlaced then
		viewerPlaced = true
		local screen = Gui.AbsoluteSize
		local x = Main.AbsolutePosition.X + Main.AbsoluteSize.X + 8
		x = math.clamp(x, 0, math.max(0, screen.X - Viewer.AbsoluteSize.X))
		local y = math.clamp(Main.AbsolutePosition.Y, 0, math.max(0, screen.Y - Viewer.AbsoluteSize.Y))
		Viewer.Position = UDim2.fromOffset(x, y)
	end
	Viewer.Visible = true
end

local function openDump(inst)
	dumpToken = dumpToken + 1
	local token = dumpToken
	note("dumping…")
	task.spawn(function()
		local ok, dump = pcall(dumpInstance, inst)
		if token ~= dumpToken then
			return
		end
		if not ok then
			dump = "-- dump failed: " .. tostring(dump)
		end
		local okP, path = pcall(getPath, inst)
		path = okP and path or ""
		local letter, color = classInfo(inst)
		local okC, class = pcall(function()
			return inst.ClassName
		end)
		showInViewer((okC and class or "?") .. " · " .. safeName(inst), path, dump, letter, color, path)
		note("dump ready — Copy")
	end)
end

ReportBtn.MouseButton1Click:Connect(function()
	if copyReport == "" then
		note("no copy report yet — run Save Place")
		return
	end
	dumpToken = dumpToken + 1 -- a pending dump must not replace the report
	showInViewer("Copy report", "latest Save Place check · Copy = clipboard", copyReport, "RP", CFG.Accent, "")
	note("report opened")
end)

CopyBtn.MouseButton1Click:Connect(function()
	if currentDump == "" then
		return
	end
	if setClip(currentDump) then
		note("copied dump (" .. #currentDump .. " chars)")
	else
		note("no setclipboard — select text + Ctrl+C")
		CodeBox:CaptureFocus()
	end
end)

PathBtn.MouseButton1Click:Connect(function()
	if currentPath == "" then
		return
	end
	note(setClip(currentPath) and "copied path" or "no setclipboard — path is in the viewer header")
end)

-- row interaction --------------------------------------------------
local function toggleEntry(entry)
	if T.mode ~= "tree" or not entry or not entry.hasKids then
		return
	end
	T.expanded[entry.inst] = not T.expanded[entry.inst]
	rebuildTree()
end

local function selectEntry(entry)
	local inst = entry.inst
	T.selected = inst
	paintAll()
	local okP, path = pcall(getPath, inst)
	note(okP and path or safeName(inst))
	openDump(inst)
	toggleEntry(entry) -- original behaviour: click also folds/unfolds
end

local function createRow()
	local row = new("TextButton", {
		Size = UDim2.new(1, -6, 0, CFG.RowH),
		BackgroundColor3 = CFG.RowHover,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Text = "",
		Visible = false,
	}, TreeScroll)
	local d = { entry = nil, hover = false }
	T.rowData[row] = d

	d.bar = new("Frame", {
		Size = UDim2.new(0, 2, 1, -6),
		Position = UDim2.fromOffset(0, 3),
		BackgroundColor3 = CFG.Accent,
		BorderSizePixel = 0,
		Visible = false,
	}, row)

	d.arrow = new("TextButton", {
		Size = UDim2.fromOffset(16, CFG.RowH),
		BackgroundTransparency = 1,
		Font = CFG.UiFontBold,
		TextSize = 10,
		TextColor3 = CFG.Dim,
		Text = "▶",
	}, row)

	d.badge = new("TextLabel", {
		Size = UDim2.fromOffset(22, 14),
		BackgroundColor3 = CFG.Dim,
		Font = CFG.UiFontBold,
		TextSize = 9,
		TextColor3 = CFG.Bg,
		Text = "O",
		BorderSizePixel = 0,
	}, row)
	corner(d.badge, 4)

	d.label = new("TextLabel", {
		BackgroundTransparency = 1,
		Font = CFG.Font,
		TextSize = CFG.TextSize,
		TextColor3 = CFG.Text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		RichText = true,
		Text = "",
	}, row)

	row.MouseEnter:Connect(function()
		d.hover = true
		paintRow(row)
	end)
	row.MouseLeave:Connect(function()
		d.hover = false
		paintRow(row)
	end)
	row.MouseButton1Click:Connect(function()
		if d.entry then
			selectEntry(d.entry)
		end
	end)
	row.MouseButton2Click:Connect(function()
		toggleEntry(d.entry)
	end)
	d.arrow.MouseButton1Click:Connect(function()
		toggleEntry(d.entry)
	end)
	T.pool[#T.pool + 1] = row
	return row
end

local function ensurePool()
	local need = math.ceil(TreeScroll.AbsoluteSize.Y / CFG.RowH) + 3
	while #T.pool < need do
		createRow()
	end
end

TreeScroll:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
	renderRows(false)
end)
TreeScroll:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
	ensurePool()
	renderRows(true)
end)

-- search (whole game, sliced) --------------------------------------
local function runFilter(text)
	T.filterGen = T.filterGen + 1
	local gen = T.filterGen
	if text == "" then
		T.mode = "tree"
		rebuildTree()
		note("browse mode")
		return
	end
	T.mode = "filter"
	task.spawn(function()
		task.wait(CFG.FilterDebounce)
		if gen ~= T.filterGen then
			return
		end
		local needle = text:lower()
		local results = {}
		local stack, top = {}, 0
		local okTop, children = pcall(game.GetChildren, game)
		if okTop then
			for i = #children, 1, -1 do
				top = top + 1
				stack[top] = children[i]
			end
		end

		local capped = false
		local sliceStart = os.clock()
		T.lastFirst = -1
		setFlat(results)
		while top > 0 do
			local inst = stack[top]
			stack[top] = nil
			top = top - 1

			local okN, name = pcall(function()
				return inst.Name:lower()
			end)
			local okK, class = pcall(function()
				return inst.ClassName:lower()
			end)
			if (okN and name:find(needle, 1, true)) or (okK and class:find(needle, 1, true)) then
				results[#results + 1] = { inst = inst, depth = 0 }
				if #results >= CFG.MaxFilterResults then
					capped = true
					break
				end
			end
			local okC, kids = pcall(inst.GetChildren, inst)
			if okC then
				for i = #kids, 1, -1 do
					top = top + 1
					stack[top] = kids[i]
				end
			end

			if os.clock() - sliceStart >= CFG.SliceSeconds then
				setFlat(results)
				note(string.format("searching… %d found", #results))
				task.wait()
				if gen ~= T.filterGen then
					return
				end
				sliceStart = os.clock()
			end
		end
		if gen ~= T.filterGen then
			return
		end
		setFlat(results)
		note(string.format("%d result%s%s", #results, #results == 1 and "" or "s", capped and " (capped — refine the search)" or ""))
	end)
end

SearchBox:GetPropertyChangedSignal("Text"):Connect(function()
	local text = SearchBox.Text:match("^%s*(.-)%s*$")
	ClearBtn.Visible = SearchBox.Text ~= ""
	runFilter(text)
end)
ClearBtn.MouseButton1Click:Connect(function()
	SearchBox.Text = ""
end)

RefreshBtn.MouseButton1Click:Connect(function()
	T.kidCache = setmetatable({}, { __mode = "k" })
	T.infoCache = setmetatable({}, { __mode = "k" })
	if T.mode == "tree" then
		rebuildTree()
		note("refreshed")
	else
		runFilter(SearchBox.Text:match("^%s*(.-)%s*$"))
	end
end)

-- go ------------------------------------------------------------------
T.expanded[workspace] = true
ensurePool()
rebuildTree()
note("click a row → dump · arrow/right-click = fold · search runs on the whole game")
print("[FW] Dex Explorer loaded")
