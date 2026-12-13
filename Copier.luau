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
	Height = 560,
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
-- Pipeline: load saver (1-5%) → time-sliced scan (5-25%) → saver call (25-99%, estimated)
-- → verify file → 100%. The saver itself reports no progress, so 25-99% is an ESTIMATE
-- from a time curve (see SAVE.EstSecondsPerInstance); 100% is only set after it returns.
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
	SliceSeconds = 0.006,        -- max scan work per frame before yielding (anti-lag)
	MaxInstances = 5000000,      -- hard bound on the scan loop
	DisableRendering = true,     -- RunService:Set3dRenderingEnabled(false) while saving
	UiInterval = 0.1,            -- UI refresh throttle (seconds)
	EstSecondsPerInstance = 0.004, -- UNCALIBRATED: only shapes the estimated bar, not the save
	EstMinTau = 15,
	Stage = { LoadEnd = 5, ScanEnd = 25, WriteEstEnd = 99 },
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
local renderOff = false

local function restoreRendering()
	if renderOff then
		renderOff = false
		pcall(RunService.Set3dRenderingEnabled, RunService, true)
	end
end
Gui.Destroying:Connect(restoreRendering)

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

local function loadSource(src)
	if typeof(loadstring) ~= "function" then
		return nil, "no loadstring"
	end
	local fn, err = loadstring(src, "saveinstance")
	if not fn then
		return nil, tostring(err)
	end
	local ok, ret = pcall(fn)
	if not ok then
		return nil, tostring(ret)
	end
	local callable = asCallable(ret)
	if not callable then
		return nil, "loader returned " .. typeof(ret)
	end
	return callable
end

-- returns saverFn, label, isNative   — or nil, errorText
local function resolveSaver()
	local notes = {}
	for i, url in ipairs(SAVE.Urls) do
		local body = httpFetch(url)
		if body and #body >= SAVE.MinSourceBytes and body:sub(1, 3) ~= "404" then
			local fn, err = loadSource(body)
			if fn then
				return fn, "USSI via url #" .. i, false
			end
			table.insert(notes, "url #" .. i .. ": " .. tostring(err))
		else
			table.insert(notes, "url #" .. i .. ": no usable body")
		end
		task.wait()
	end
	if typeof(readfile) == "function" and typeof(isfile) == "function" then
		local okHas, has = pcall(isfile, SAVE.CachePath)
		if okHas and has then
			local okRead, cached = pcall(readfile, SAVE.CachePath)
			if okRead and type(cached) == "string" and #cached >= SAVE.MinSourceBytes then
				local fn, err = loadSource(cached)
				if fn then
					return fn, "USSI from local cache", false
				end
				table.insert(notes, "cache: " .. tostring(err))
			else
				table.insert(notes, "cache: unreadable")
			end
		else
			table.insert(notes, "cache: none")
		end
	end
	if typeof(saveinstance) == "function" then
		return saveinstance, "native saveinstance", true
	end
	return nil, "no saver available (" .. table.concat(notes, "; ") .. ", no native saveinstance)"
end

-- Walks the whole tree without a recursion stack, yielding every SliceSeconds.
-- Counts only; nothing is held per instance, so memory stays flat.
local function scanTree(onProgress)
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

	local count, scripts = 0, 0
	local sliceStart = os.clock()
	while top > 0 and count < SAVE.MaxInstances do
		local inst = stack[top]
		stack[top] = nil
		top = top - 1
		count = count + 1

		local okS, isS = pcall(inst.IsA, inst, "LuaSourceContainer")
		if okS and isS then
			scripts = scripts + 1
		end
		local okK, kids = pcall(inst.GetChildren, inst)
		if okK then
			for i = 1, #kids do
				push(kids[i])
			end
		end

		if os.clock() - sliceStart >= SAVE.SliceSeconds then
			onProgress(count, top)
			task.wait()
			sliceStart = os.clock()
		end
	end
	return { count = count, scripts = scripts, truncated = top > 0 }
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
	setProgress(1, "checking executor functions…", CFG.Accent, true)
	reportCaps()

	-- 1. load saver
	setProgress(2, "loading saver…", CFG.Accent, true)
	local saver, label, isNative = resolveSaver()
	if not saver then
		setProgress(barState.pct, "save failed: " .. tostring(label), SAVE.Red, true)
		warn("[FW] Save Place:", label)
		return
	end
	setProgress(S.LoadEnd, "saver: " .. label, CFG.Accent, true)

	-- 3D rendering off = far less lag while the saver hammers the client
	if SAVE.DisableRendering then
		renderOff = pcall(RunService.Set3dRenderingEnabled, RunService, false)
	end

	-- 2. scan (sliced)
	local scan = scanTree(function(count, pending)
		local frac = count / (count + pending)
		setProgress(S.LoadEnd + (S.ScanEnd - S.LoadEnd) * frac, string.format("scanning… %d instances", count))
	end)
	setProgress(S.ScanEnd, string.format("scanned %d instances (%d scripts)", scan.count, scan.scripts), CFG.Accent, true)
	task.wait(0.2)

	-- 3. saver call (opaque) with an estimated bar
	local placeName = (game.Name ~= "" and game.Name or "Place") .. "_" .. tostring(game.PlaceId)
	placeName = placeName:gsub("[^%w_%-]", "_")
	local options = {
		FilePath = placeName,
		mode = "full",
		ShowStatus = true,
		noscripts = false,
		timeout = 20,
		NilInstances = true,
		IsolateStarterPlayer = true,
		RemovePlayerCharacters = true,
	}

	local writing = true
	local t0 = os.clock()
	local tau = math.max(SAVE.EstMinTau, scan.count * SAVE.EstSecondsPerInstance)
	task.spawn(function()
		while writing and saveBusy do
			local t = os.clock() - t0
			local p = S.ScanEnd + (S.WriteEstEnd - S.ScanEnd) * (1 - math.exp(-t / tau))
			setProgress(p, string.format("writing file · est. progress (saver reports none) · %ds", math.floor(t)), CFG.Accent, true)
			task.wait(0.25)
		end
	end)

	local okSave, result, dropped = callSaver(saver, isNative, options, placeName)
	writing = false

	if not okSave then
		setProgress(barState.pct, "save error: " .. tostring(result), SAVE.Red, true)
		warn("[FW] Save Place error:", result)
		return
	end

	-- 4. verify + finish
	local path, couldCheck = locateOutput(result, placeName)
	local notes = {}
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
	local suffix = #notes > 0 and (" · " .. table.concat(notes, " · ")) or ""

	if path then
		local msg = "100% ready for Studio → " .. path .. suffix
		setProgress(100, msg, SAVE.Green, true)
		print("[FW] Save Place:", msg)
	elseif couldCheck then
		local msg = "saver returned OK but no file found — check executor workspace folder" .. suffix
		setProgress(99, msg, SAVE.Amber, true)
		warn("[FW] Save Place:", msg)
	else
		local msg = "100% saver returned OK (file not verifiable: no isfile)" .. suffix
		setProgress(100, msg, SAVE.Green, true)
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
	SaveBtn.Text = "Saving…"
	SaveBtn.BackgroundColor3 = Color3.fromRGB(90, 90, 50)

	task.spawn(function()
		local ok, err = pcall(savePipeline)
		restoreRendering()
		if not ok then
			setProgress(barState.pct, "save crashed (caught): " .. tostring(err), SAVE.Red, true)
			warn("[FW] Save Place pipeline error:", err)
		end
		SaveBtn.Text = "Save Place"
		SaveBtn.BackgroundColor3 = Color3.fromRGB(50, 140, 80)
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
		currentDump = dump
		local okP, path = pcall(getPath, inst)
		currentPath = okP and path or ""
		if #dump > CFG.MaxView then
			CodeBox.Text = utf8Cut(dump, CFG.MaxView)
				.. string.format("\n\n-- … viewer truncated (%d of %d chars). Copy copies the full dump.", CFG.MaxView, #dump)
		else
			CodeBox.Text = dump
		end
		CodeScroll.CanvasPosition = Vector2.new(0, 0)
		local letter, color = classInfo(inst)
		VBadge.Text = letter
		VBadge.BackgroundColor3 = color
		local okC, class = pcall(function()
			return inst.ClassName
		end)
		VTitle.Text = (okC and class or "?") .. " · " .. safeName(inst)
		VSub.Text = currentPath
		if not viewerPlaced then
			viewerPlaced = true
			local screen = Gui.AbsoluteSize
			local x = Main.AbsolutePosition.X + Main.AbsoluteSize.X + 8
			x = math.clamp(x, 0, math.max(0, screen.X - Viewer.AbsoluteSize.X))
			local y = math.clamp(Main.AbsolutePosition.Y, 0, math.max(0, screen.Y - Viewer.AbsoluteSize.Y))
			Viewer.Position = UDim2.fromOffset(x, y)
		end
		Viewer.Visible = true
		note("dump ready — Copy")
	end)
end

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
