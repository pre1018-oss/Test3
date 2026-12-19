local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local VERSION_TEXT = "Valentine R1.1"

local C_BLACK = Color3.fromRGB(0, 0, 0)
local C_WHITE = Color3.fromRGB(255, 255, 255)
local C_PANEL = Color3.fromRGB(28, 28, 30)
local C_CARD = Color3.fromRGB(44, 44, 46)
local C_DARK_GRAY = Color3.fromRGB(62, 62, 66)
local C_LIGHT_GRAY = Color3.fromRGB(185, 185, 192)
local C_BORDER_LIGHT = Color3.fromRGB(165, 165, 170)
local C_RED_BTN = Color3.fromRGB(175, 34, 28)
local C_ORANGE = Color3.fromRGB(255, 159, 10)
local C_GREEN = Color3.fromRGB(48, 209, 88)
local C_BLUE = Color3.fromRGB(10, 132, 255)
local C_TEXT = Color3.fromRGB(242, 242, 247)
local C_MUTED = Color3.fromRGB(165, 165, 172)

local ANCHOR_RESPAWN_GRACE_SEC = 5.0
local FAR_SPOT_DIST_THRESHOLD = 50.0
local SPOT_ARRIVAL_TOLERANCE = 3.5
local MICRO_DOUBLE_TAP_SEC = 0.32
local ANTI_TP_SUPPRESS_SEC = 3.0

local DEFAULT_FIXED_SPOTS = {
	{
		key = "floor",
		name = "Floor",
		cf = CFrame.new(-197, 1163, -122),
		locked = true,
	},
	{
		key = "ev",
		name = "E/V",
		cf = CFrame.new(-178, 454, -129),
		locked = true,
	},
}

local function safeFont(name, fallback)
	local ok, f = pcall(function() return Enum.Font[name] end)
	return (ok and f) or fallback or Enum.Font.SourceSans
end

local FONT_BOLD = safeFont("GothamBold", Enum.Font.SourceSansBold)
local FONT_MED = safeFont("GothamMedium", Enum.Font.SourceSans)

local function cleanText(inst)
	if inst and (inst:IsA("TextLabel") or inst:IsA("TextButton") or inst:IsA("TextBox")) then
		inst.TextStrokeTransparency = 1
	end
	return inst
end

local SCALE = 0.7
local TILE_SIZE = math.floor(42 * SCALE)
local TILE_GAP = math.max(2, math.floor(3 * SCALE))
local PAD_X = math.floor(8 * SCALE)
local GRID_TOP = math.floor(14 * SCALE)
local GRID_TO_BAR_GAP = math.floor(8 * SCALE)
local COORD_BAR_H = math.floor(20 * SCALE)
local BOTTOM_PAD = math.floor(6 * SCALE)
local MICRO_SIZE = UDim2.fromOffset(44, 44)
local FULL_MENU_W = 248
local FULL_MENU_H = 224

local DUAL_W = TILE_SIZE * 2 + TILE_GAP
local TOTAL_GRID_W = TILE_SIZE * 4 + TILE_GAP * 3
local COMPACT_GRID_H = (TILE_SIZE * 3) + (TILE_GAP * 2)

local function calcCompactSize()
	return UDim2.fromOffset(
		TOTAL_GRID_W + PAD_X * 2,
		GRID_TOP + COMPACT_GRID_H + GRID_TO_BAR_GAP + COORD_BAR_H + BOTTOM_PAD
	)
end

local COMPACT_SIZE = calcCompactSize()

local state = {
	keepPos = false,
	coordAnchor = false,
	lockLandscape = true,
	antiTeleport = true,
	menuLocked = false,
	micro = false,
	fullMenu = false,
	movingToSpot = false,
	activeFixedMoveKey = nil,
	pendingFarTeleportCf = nil,
	respawnAtSpotIndex = nil,
	respawnAtFixedKey = nil,
	activeSpotDisplayIndex = 1,
}

local spots = {}
local nextSpotSeq = 0

local isDestroyed = false
local conns, charConns = {}, {}
local char, hum, root = nil, nil, nil
local lastSafeCf, lockedCf, lastValidCf = nil, nil, nil
local antiTpSuppressUntil = 0
local menuPos = UDim2.fromScale(0.66, 0.24)
local microPos = UDim2.fromScale(0.84, 0.24)
local anchorGraceUntil = 0
local hbConn = nil
local saveTimer = 0
local coordTimer = 0
local savedScreenOrientation = nil
local lastMicroTapTime = 0
local microDidDrag = false

local cleanup = function() end
local layoutFullMenu = function() end
local refreshSpotListUI = function() end
local refreshVisuals = function() end
local refreshCoordDisplay = function() end
local clampFrameToScreen = function() end
local resetAllSettings = function() end

local spotIndexBox = nil

local function track(c)
	if c then table.insert(conns, c) end
	return c
end

local function findFixedSpotByKey(key)
	for _, sp in ipairs(DEFAULT_FIXED_SPOTS) do
		if sp.key == key then
			return sp
		end
	end
	return nil
end

local function getActiveMoveTarget()
	if state.activeFixedMoveKey then
		local fsp = findFixedSpotByKey(state.activeFixedMoveKey)
		if fsp then return fsp.cf end
	end
	local idx = tonumber(string.match(spotIndexBox and spotIndexBox.Text or "", "%d+"))
	local targetSpot = (idx and spots[idx]) or nil
	return targetSpot and targetSpot.cf or nil
end

local function suppressAntiTeleport(sec)
	antiTpSuppressUntil = math.max(antiTpSuppressUntil, os.clock() + (sec or ANTI_TP_SUPPRESS_SEC))
end

local function applyScreenRotationLock()
	if isDestroyed then return end
	pcall(function()
		if savedScreenOrientation == nil then
			savedScreenOrientation = playerGui.ScreenOrientation
		end
		if state.lockLandscape then
			playerGui.ScreenOrientation = Enum.ScreenOrientation.LandscapeSensor
		else
			playerGui.ScreenOrientation = savedScreenOrientation or Enum.ScreenOrientation.Default
		end
	end)
end

local function restoreScreenRotationLock()
	pcall(function()
		if savedScreenOrientation ~= nil then
			playerGui.ScreenOrientation = savedScreenOrientation
			savedScreenOrientation = nil
		else
			playerGui.ScreenOrientation = Enum.ScreenOrientation.Default
		end
	end)
end

local gui = Instance.new("ScreenGui")
gui.Name = "ValentineR1Gui"
gui.ResetOnSpawn = false
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
pcall(function() gui.IgnoreGuiInset = true end)
gui.Parent = playerGui

local spotMarkerFolder = Instance.new("Folder")
spotMarkerFolder.Name = "ValentineR1SpotMarkers"
spotMarkerFolder.Parent = workspace

local function destroySpotMarker(sp)
	if sp and sp.marker then
		pcall(function() sp.marker:Destroy() end)
		sp.marker = nil
	end
end

local function clearAllSpotMarkers()
	for _, sp in ipairs(spots) do
		destroySpotMarker(sp)
	end
	pcall(function()
		spotMarkerFolder:ClearAllChildren()
	end)
end

local function createOrUpdateSpotMarker(idx, sp)
	if isDestroyed or not sp or not sp.cf or sp.locked then return end
	local isHereRp = (state.respawnAtSpotIndex == idx)
	local markerColor = isHereRp and C_GREEN or C_ORANGE

	if not sp.marker or not sp.marker.Parent then
		local part = Instance.new("Part")
		part.Name = "SpotMarker_" .. tostring(sp.id)
		part.Size = Vector3.new(0.25, 3.6, 3.6)
		part.Shape = Enum.PartType.Cylinder
		part.Anchored = true
		part.CanCollide = false
		part.CanTouch = false
		part.CanQuery = false
		part.Material = Enum.Material.Neon
		part.Color = markerColor
		part.Transparency = 0.45
		part.CFrame = CFrame.new(sp.cf.Position - Vector3.new(0, 2.8, 0)) * CFrame.Angles(0, 0, math.rad(90))
		part.Parent = spotMarkerFolder

		local bb = Instance.new("BillboardGui")
		bb.Name = "SpotTag"
		bb.Adornee = part
		bb.Size = UDim2.fromOffset(110, 22)
		bb.StudsOffset = Vector3.new(0, 3.2, 0)
		bb.AlwaysOnTop = true
		bb.Parent = part

		local pill = Instance.new("Frame")
		pill.Name = "Pill"
		pill.Size = UDim2.fromScale(1, 1)
		pill.BackgroundColor3 = C_BLACK
		pill.BackgroundTransparency = 0.35
		pill.BorderSizePixel = 0
		pill.Parent = bb
		Instance.new("UICorner", pill).CornerRadius = UDim.new(1, 0)

		local st = Instance.new("UIStroke", pill)
		st.Name = "Ring"
		st.Color = markerColor
		st.Thickness = 1.5
		st.Transparency = 0.1

		local lbl = cleanText(Instance.new("TextLabel"))
		lbl.Name = "Label"
		lbl.Size = UDim2.new(1, -10, 1, 0)
		lbl.Position = UDim2.fromOffset(5, 0)
		lbl.BackgroundTransparency = 1
		lbl.TextColor3 = markerColor
		lbl.TextSize = 10
		lbl.Font = FONT_BOLD
		lbl.TextTruncate = Enum.TextTruncate.AtEnd
		lbl.Text = tostring(idx) .. " · " .. tostring(sp.name)
		lbl.Parent = pill

		sp.marker = part
	else
		sp.marker.Color = markerColor
		sp.marker.CFrame = CFrame.new(sp.cf.Position - Vector3.new(0, 2.8, 0)) * CFrame.Angles(0, 0, math.rad(90))
		local bb = sp.marker:FindFirstChild("SpotTag")
		local pill = bb and bb:FindFirstChild("Pill")
		local st = pill and pill:FindFirstChild("Ring")
		local lbl = pill and pill:FindFirstChild("Label")
		if st then st.Color = markerColor end
		if lbl then
			lbl.TextColor3 = markerColor
			lbl.Text = tostring(idx) .. " · " .. tostring(sp.name)
		end
	end
end

local function refreshAllSpotMarkers()
	if isDestroyed then return end
	for idx, sp in ipairs(spots) do
		createOrUpdateSpotMarker(idx, sp)
	end
end

local function isAnchorEnforcingNow()
	return state.coordAnchor and lockedCf ~= nil and os.clock() >= anchorGraceUntil
end

local function snapRootToCFrame(cf)
	local r = root or (player.Character and player.Character:FindFirstChild("HumanoidRootPart"))
	local h = hum or (player.Character and player.Character:FindFirstChildOfClass("Humanoid"))
	if not r or not cf then return end
	pcall(function()
		if h then
			h.Sit = false
			h.PlatformStand = false
		end
		r.AssemblyLinearVelocity = Vector3.zero
		r.AssemblyAngularVelocity = Vector3.zero
		r.CFrame = cf
		lastValidCf = cf
	end)
end

local function stepAntiTeleport(r, dt)
	if isDestroyed or not state.antiTeleport or state.movingToSpot or state.coordAnchor then return end
	if not r or not r.Parent then
		lastValidCf = nil
		return
	end
	if os.clock() < antiTpSuppressUntil then
		lastValidCf = r.CFrame
		return
	end
	if not lastValidCf then
		lastValidCf = r.CFrame
		return
	end
	local dist = (r.Position - lastValidCf.Position).Magnitude
	local maxAllowed = math.max(28, (r.AssemblyLinearVelocity.Magnitude * math.max(dt, 0.016)) + 16)
	if dist > maxAllowed then
		snapRootToCFrame(lastValidCf)
	else
		lastValidCf = r.CFrame
	end
end

local microFrame = Instance.new("Frame")
microFrame.Name = "ValentineR1MicroFrame"
microFrame.Size = MICRO_SIZE
microFrame.Position = microPos
microFrame.BackgroundTransparency = 1
microFrame.BorderSizePixel = 0
microFrame.Active = true
microFrame.Visible = false
microFrame.Parent = gui

local microBtn = Instance.new("TextButton")
microBtn.Name = "MicroToggle"
microBtn.Size = UDim2.fromScale(1, 1)
microBtn.Position = UDim2.fromOffset(0, 0)
microBtn.BackgroundColor3 = C_DARK_GRAY
microBtn.BorderSizePixel = 0
microBtn.Text = ""
microBtn.AutoButtonColor = false
microBtn.Active = true
microBtn.Parent = microFrame
Instance.new("UICorner", microBtn).CornerRadius = UDim.new(1, 0)

local microInnerRing = Instance.new("Frame")
microInnerRing.Size = UDim2.new(1, -10, 1, -10)
microInnerRing.Position = UDim2.fromOffset(5, 5)
microInnerRing.BackgroundColor3 = C_LIGHT_GRAY
microInnerRing.BorderSizePixel = 0
microInnerRing.Active = false
microInnerRing.Parent = microBtn
Instance.new("UICorner", microInnerRing).CornerRadius = UDim.new(1, 0)

local microCenterCut = Instance.new("Frame")
microCenterCut.Size = UDim2.new(1, -6, 1, -6)
microCenterCut.Position = UDim2.fromOffset(3, 3)
microCenterCut.BackgroundColor3 = C_DARK_GRAY
microCenterCut.BorderSizePixel = 0
microCenterCut.Active = false
microCenterCut.Parent = microInnerRing
Instance.new("UICorner", microCenterCut).CornerRadius = UDim.new(1, 0)

local mainFrame = Instance.new("Frame")
mainFrame.Name = "ValentineR1Frame"
mainFrame.Size = COMPACT_SIZE
mainFrame.Position = menuPos
mainFrame.BackgroundColor3 = C_BLACK
mainFrame.BackgroundTransparency = 1
mainFrame.BorderSizePixel = 0
mainFrame.Active = true
mainFrame.Parent = gui
Instance.new("UICorner", mainFrame).CornerRadius = UDim.new(0, 14)

local mainStroke = Instance.new("UIStroke", mainFrame)
mainStroke.Color = C_BORDER_LIGHT
mainStroke.Thickness = 1
mainStroke.Enabled = false

local compactGrid = Instance.new("Frame")
compactGrid.Name = "CompactGrid"
compactGrid.Size = UDim2.new(1, -PAD_X * 2, 0, COMPACT_GRID_H)
compactGrid.Position = UDim2.fromOffset(PAD_X, GRID_TOP)
compactGrid.BackgroundTransparency = 1
compactGrid.Active = true
compactGrid.Parent = mainFrame

local compactLayout = Instance.new("UIListLayout", compactGrid)
compactLayout.FillDirection = Enum.FillDirection.Vertical
compactLayout.Padding = UDim.new(0, TILE_GAP)
compactLayout.SortOrder = Enum.SortOrder.LayoutOrder

local function makeRow(order)
	local r = Instance.new("Frame")
	r.LayoutOrder = order
	r.Size = UDim2.new(1, 0, 0, TILE_SIZE)
	r.BackgroundTransparency = 1
	r.Active = true
	r.Parent = compactGrid

	local l = Instance.new("UIListLayout", r)
	l.FillDirection = Enum.FillDirection.Horizontal
	l.Padding = UDim.new(0, TILE_GAP)
	l.SortOrder = Enum.SortOrder.LayoutOrder
	return r
end

local function makeCircle(parent, order, txt, bg, w, tSize)
	local b = cleanText(Instance.new("TextButton"))
	b.LayoutOrder = order
	b.Size = UDim2.fromOffset(w or TILE_SIZE, TILE_SIZE)
	b.BackgroundColor3 = bg or C_DARK_GRAY
	b.BorderSizePixel = 0
	b.Text = txt
	b.TextColor3 = C_TEXT
	b.TextSize = tSize or 8
	b.Font = FONT_BOLD
	b.AutoButtonColor = false
	b.Active = true
	b.Parent = parent
	Instance.new("UICorner", b).CornerRadius = UDim.new(1, 0)
	return b
end

local topRow = makeRow(1)
local rotLockBtn = makeCircle(topRow, 1, "ROT", C_ORANGE, TILE_SIZE, 8)
local antiTpBtn = makeCircle(topRow, 2, "TP/x", C_ORANGE, TILE_SIZE, 7)
local openFullMenuBtn = makeCircle(topRow, 3, "+", C_ORANGE, TILE_SIZE, 12)
local xMicroBtn = makeCircle(topRow, 4, "x", C_RED_BTN, TILE_SIZE, 13)

local caRpRow = makeRow(2)
local caBtn = makeCircle(caRpRow, 1, "PIN", C_DARK_GRAY, DUAL_W, 9)
local rpBtn = makeCircle(caRpRow, 2, "RP", C_DARK_GRAY, DUAL_W, 9)

local spotActionRow = makeRow(3)
local addSpotBtn = makeCircle(spotActionRow, 1, "+", C_DARK_GRAY, TILE_SIZE, 12)
local delSpotBtn = makeCircle(spotActionRow, 2, "-", C_DARK_GRAY, TILE_SIZE, 12)

spotIndexBox = cleanText(Instance.new("TextBox"))
spotIndexBox.Name = "SpotIndexInput"
spotIndexBox.LayoutOrder = 3
spotIndexBox.Size = UDim2.fromOffset(TILE_SIZE, TILE_SIZE)
spotIndexBox.BackgroundColor3 = C_CARD
spotIndexBox.BorderSizePixel = 0
spotIndexBox.Text = "1"
spotIndexBox.PlaceholderText = "#"
spotIndexBox.PlaceholderColor3 = C_MUTED
spotIndexBox.TextColor3 = C_ORANGE
spotIndexBox.TextSize = 9
spotIndexBox.Font = FONT_BOLD
spotIndexBox.ClearTextOnFocus = false
spotIndexBox.Active = true
spotIndexBox.Parent = spotActionRow
Instance.new("UICorner", spotIndexBox).CornerRadius = UDim.new(1, 0)

local goSpotBtn = makeCircle(spotActionRow, 4, "GO", C_ORANGE, TILE_SIZE, 8)

local coordInfoBar = Instance.new("Frame")
coordInfoBar.Name = "CoordInfoBar"
coordInfoBar.Size = UDim2.new(1, -PAD_X * 2, 0, COORD_BAR_H)
coordInfoBar.Position = UDim2.fromOffset(PAD_X, GRID_TOP + COMPACT_GRID_H + GRID_TO_BAR_GAP)
coordInfoBar.BackgroundColor3 = C_BLACK
coordInfoBar.BorderSizePixel = 0
coordInfoBar.ClipsDescendants = true
coordInfoBar.Active = true
coordInfoBar.Parent = mainFrame
Instance.new("UICorner", coordInfoBar).CornerRadius = UDim.new(1, 0)

local coordInfoStroke = Instance.new("UIStroke", coordInfoBar)
coordInfoStroke.Color = C_BORDER_LIGHT
coordInfoStroke.Thickness = 0.8
coordInfoStroke.Transparency = 0.45

local coordInfoLbl = cleanText(Instance.new("TextLabel"))
coordInfoLbl.Name = "CoordLabel"
coordInfoLbl.Size = UDim2.new(1, -8, 1, 0)
coordInfoLbl.Position = UDim2.fromOffset(4, 0)
coordInfoLbl.BackgroundTransparency = 1
coordInfoLbl.Text = "X:0 Y:0 Z:0"
coordInfoLbl.TextColor3 = C_ORANGE
coordInfoLbl.TextSize = 7
coordInfoLbl.Font = FONT_BOLD
coordInfoLbl.TextXAlignment = Enum.TextXAlignment.Center
coordInfoLbl.TextYAlignment = Enum.TextYAlignment.Center
coordInfoLbl.TextTruncate = Enum.TextTruncate.AtEnd
coordInfoLbl.Active = false
coordInfoLbl.Parent = coordInfoBar

local fullMenuFrame = Instance.new("Frame")
fullMenuFrame.Name = "FullMenuFrame"
fullMenuFrame.Size = UDim2.fromOffset(FULL_MENU_W, FULL_MENU_H)
fullMenuFrame.Position = UDim2.fromOffset(0, 0)
fullMenuFrame.BackgroundColor3 = C_BLACK
fullMenuFrame.BorderSizePixel = 0
fullMenuFrame.Active = true
fullMenuFrame.Visible = false
fullMenuFrame.Parent = mainFrame
Instance.new("UICorner", fullMenuFrame).CornerRadius = UDim.new(0, 14)

local fullStroke = Instance.new("UIStroke", fullMenuFrame)
fullStroke.Color = C_BORDER_LIGHT
fullStroke.Thickness = 1
fullStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border

local fullHeader = Instance.new("Frame")
fullHeader.Name = "Header"
fullHeader.Size = UDim2.new(1, 0, 0, 26)
fullHeader.BackgroundColor3 = C_PANEL
fullHeader.BorderSizePixel = 0
fullHeader.Active = true
fullHeader.Parent = fullMenuFrame
Instance.new("UICorner", fullHeader).CornerRadius = UDim.new(0, 14)

local fullHeaderCover = Instance.new("Frame")
fullHeaderCover.Size = UDim2.new(1, 0, 0, 10)
fullHeaderCover.Position = UDim2.new(0, 0, 1, -10)
fullHeaderCover.BackgroundColor3 = C_PANEL
fullHeaderCover.BorderSizePixel = 0
fullHeaderCover.Active = false
fullHeaderCover.Parent = fullHeader

local versionLabel = cleanText(Instance.new("TextLabel"))
versionLabel.Name = "VersionLabel"
versionLabel.Size = UDim2.new(1, -96, 1, 0)
versionLabel.Position = UDim2.fromOffset(10, 0)
versionLabel.BackgroundTransparency = 1
versionLabel.Text = VERSION_TEXT
versionLabel.TextColor3 = C_LIGHT_GRAY
versionLabel.TextSize = 9
versionLabel.Font = FONT_MED
versionLabel.TextXAlignment = Enum.TextXAlignment.Left
versionLabel.TextYAlignment = Enum.TextYAlignment.Center
versionLabel.TextTruncate = Enum.TextTruncate.AtEnd
versionLabel.Active = false
versionLabel.Parent = fullHeader

local menuAddSpotBtn = cleanText(Instance.new("TextButton"))
menuAddSpotBtn.Name = "MenuAddSpotBtn"
menuAddSpotBtn.Size = UDim2.fromOffset(24, 18)
menuAddSpotBtn.Position = UDim2.new(1, -78, 0.5, -9)
menuAddSpotBtn.BackgroundColor3 = C_CARD
menuAddSpotBtn.BorderSizePixel = 0
menuAddSpotBtn.Text = "+S"
menuAddSpotBtn.TextColor3 = C_ORANGE
menuAddSpotBtn.TextSize = 8
menuAddSpotBtn.Font = FONT_BOLD
menuAddSpotBtn.AutoButtonColor = false
menuAddSpotBtn.Active = true
menuAddSpotBtn.Parent = fullHeader
Instance.new("UICorner", menuAddSpotBtn).CornerRadius = UDim.new(0, 6)

local menuDelSpotBtn = cleanText(Instance.new("TextButton"))
menuDelSpotBtn.Name = "MenuDelSpotBtn"
menuDelSpotBtn.Size = UDim2.fromOffset(24, 18)
menuDelSpotBtn.Position = UDim2.new(1, -52, 0.5, -9)
menuDelSpotBtn.BackgroundColor3 = C_CARD
menuDelSpotBtn.BorderSizePixel = 0
menuDelSpotBtn.Text = "-S"
menuDelSpotBtn.TextColor3 = C_RED_BTN
menuDelSpotBtn.TextSize = 8
menuDelSpotBtn.Font = FONT_BOLD
menuDelSpotBtn.AutoButtonColor = false
menuDelSpotBtn.Active = true
menuDelSpotBtn.Parent = fullHeader
Instance.new("UICorner", menuDelSpotBtn).CornerRadius = UDim.new(0, 6)

local backToCompactBtn = cleanText(Instance.new("TextButton"))
backToCompactBtn.Name = "BackToCompactBtn"
backToCompactBtn.Size = UDim2.fromOffset(22, 18)
backToCompactBtn.Position = UDim2.new(1, -26, 0.5, -9)
backToCompactBtn.BackgroundColor3 = C_CARD
backToCompactBtn.BorderSizePixel = 0
backToCompactBtn.Text = "<"
backToCompactBtn.TextColor3 = C_ORANGE
backToCompactBtn.TextSize = 11
backToCompactBtn.Font = FONT_BOLD
backToCompactBtn.AutoButtonColor = false
backToCompactBtn.Active = true
backToCompactBtn.Parent = fullHeader
Instance.new("UICorner", backToCompactBtn).CornerRadius = UDim.new(0, 8)

local spotListSec = Instance.new("Frame")
spotListSec.Name = "SpotListSection"
spotListSec.Size = UDim2.new(1, -12, 0, 158)
spotListSec.Position = UDim2.fromOffset(6, 32)
spotListSec.BackgroundColor3 = C_PANEL
spotListSec.BorderSizePixel = 0
spotListSec.Active = true
spotListSec.Parent = fullMenuFrame
Instance.new("UICorner", spotListSec).CornerRadius = UDim.new(0, 8)

local spotScroll = Instance.new("ScrollingFrame")
spotScroll.Name = "SpotScroll"
spotScroll.Size = UDim2.new(1, -8, 1, -8)
spotScroll.Position = UDim2.fromOffset(4, 4)
spotScroll.BackgroundTransparency = 1
spotScroll.BorderSizePixel = 0
spotScroll.ScrollBarThickness = 2
spotScroll.ScrollBarImageColor3 = C_ORANGE
spotScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
spotScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
spotScroll.Active = true
spotScroll.Parent = spotListSec

local spotLay = Instance.new("UIListLayout", spotScroll)
spotLay.Padding = UDim.new(0, 4)
spotLay.SortOrder = Enum.SortOrder.LayoutOrder

local bottomRow = Instance.new("Frame")
bottomRow.Name = "BottomActionRow"
bottomRow.Size = UDim2.new(1, -12, 0, 24)
bottomRow.Position = UDim2.fromOffset(6, 194)
bottomRow.BackgroundTransparency = 1
bottomRow.Active = false
bottomRow.Parent = fullMenuFrame

local resetBtn = cleanText(Instance.new("TextButton"))
resetBtn.Name = "ResetBtn"
resetBtn.Size = UDim2.new(1 / 3, -3, 1, 0)
resetBtn.Position = UDim2.fromOffset(0, 0)
resetBtn.BackgroundColor3 = C_BLUE
resetBtn.BorderSizePixel = 0
resetBtn.Text = "Reset"
resetBtn.TextColor3 = C_TEXT
resetBtn.TextSize = 9
resetBtn.Font = FONT_BOLD
resetBtn.AutoButtonColor = false
resetBtn.Active = true
resetBtn.Parent = bottomRow
Instance.new("UICorner", resetBtn).CornerRadius = UDim.new(0, 8)

local offBtn = cleanText(Instance.new("TextButton"))
offBtn.Name = "OffBtn"
offBtn.Size = UDim2.new(1 / 3, -3, 1, 0)
offBtn.Position = UDim2.new(1 / 3, 1.5, 0, 0)
offBtn.BackgroundColor3 = C_RED_BTN
offBtn.BorderSizePixel = 0
offBtn.Text = "OFF"
offBtn.TextColor3 = C_TEXT
offBtn.TextSize = 10
offBtn.Font = FONT_BOLD
offBtn.AutoButtonColor = false
offBtn.Active = true
offBtn.Parent = bottomRow
Instance.new("UICorner", offBtn).CornerRadius = UDim.new(0, 8)

local pinMenuBtn = cleanText(Instance.new("TextButton"))
pinMenuBtn.Name = "PinMenuBtn"
pinMenuBtn.Size = UDim2.new(1 / 3, -3, 1, 0)
pinMenuBtn.Position = UDim2.new(2 / 3, 3, 0, 0)
pinMenuBtn.BackgroundColor3 = C_CARD
pinMenuBtn.BorderSizePixel = 0
pinMenuBtn.Text = "PIN:OFF"
pinMenuBtn.TextColor3 = C_TEXT
pinMenuBtn.TextSize = 9
pinMenuBtn.Font = FONT_BOLD
pinMenuBtn.AutoButtonColor = false
pinMenuBtn.Active = true
pinMenuBtn.Parent = bottomRow
Instance.new("UICorner", pinMenuBtn).CornerRadius = UDim.new(0, 8)

refreshCoordDisplay = function()
	if isDestroyed then return end
	local r = root or (player.Character and player.Character:FindFirstChild("HumanoidRootPart"))
	if r and r.Parent then
		local p = r.Position
		coordInfoLbl.Text = string.format("X:%.0f Y:%.0f Z:%.0f", p.X, p.Y, p.Z)
		coordInfoLbl.TextColor3 = state.coordAnchor and C_GREEN or C_ORANGE
	else
		coordInfoLbl.Text = "X:0 Y:0 Z:0"
		coordInfoLbl.TextColor3 = C_MUTED
	end
end

clampFrameToScreen = function(frame, fallbackSize)
	if isDestroyed or not frame or not frame.Parent then return end
	local cam = workspace.CurrentCamera
	local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
	local w = frame.AbsoluteSize.X
	local h = frame.AbsoluteSize.Y
	if w <= 0 or h <= 0 then
		w = fallbackSize.X.Offset
		h = fallbackSize.Y.Offset
	end
	local margin = 4
	local maxX = math.max(margin, vp.X - w - margin)
	local maxY = math.max(margin, vp.Y - h - margin)

	local curX = (frame.Position.X.Scale * vp.X) + frame.Position.X.Offset
	local curY = (frame.Position.Y.Scale * vp.Y) + frame.Position.Y.Offset
	if curX < margin or curX > maxX or curY < margin or curY > maxY then
		local clampedX = math.clamp(curX, margin, maxX)
		local clampedY = math.clamp(curY, margin, maxY)
		frame.Position = UDim2.new(
			frame.Position.X.Scale,
			math.floor((clampedX - (frame.Position.X.Scale * vp.X)) + 0.5),
			frame.Position.Y.Scale,
			math.floor((clampedY - (frame.Position.Y.Scale * vp.Y)) + 0.5)
		)
	end
	if frame == mainFrame then
		menuPos = frame.Position
	elseif frame == microFrame then
		microPos = frame.Position
	end
end

layoutFullMenu = function()
	if isDestroyed then return end
	spotListSec.Position = UDim2.fromOffset(6, 32)
	spotListSec.Size = UDim2.new(1, -12, 0, FULL_MENU_H - 66)
	bottomRow.Position = UDim2.fromOffset(6, FULL_MENU_H - 30)
	fullMenuFrame.Size = UDim2.fromOffset(FULL_MENU_W, FULL_MENU_H)
	if state.fullMenu and not state.micro then
		mainFrame.Size = fullMenuFrame.Size
	end
	clampFrameToScreen(mainFrame, fullMenuFrame.Size)
end

local function applyViewMode()
	if isDestroyed then return end

	if state.micro then
		microFrame.Position = microPos
		microFrame.Visible = true
		mainFrame.Visible = false
		clampFrameToScreen(microFrame, MICRO_SIZE)
	else
		microFrame.Visible = false
		mainFrame.Visible = true
		mainFrame.Position = menuPos
		fullMenuFrame.Visible = state.fullMenu
		compactGrid.Visible = not state.fullMenu
		coordInfoBar.Visible = not state.fullMenu
		mainFrame.BackgroundTransparency = state.fullMenu and 0 or 1
		mainStroke.Enabled = state.fullMenu

		if state.fullMenu then
			layoutFullMenu()
			refreshSpotListUI()
		else
			mainFrame.Size = COMPACT_SIZE
			refreshCoordDisplay()
			clampFrameToScreen(mainFrame, COMPACT_SIZE)
		end
	end
	refreshVisuals()
end

local function setMicroMode(on)
	if isDestroyed then return end
	lastMicroTapTime = 0
	microDidDrag = false
	state.micro = on
	if on then state.fullMenu = false end
	applyViewMode()
end

local function setFullMenuMode(on)
	if isDestroyed then return end
	state.micro = false
	state.fullMenu = on
	applyViewMode()
end

local function setMenuLocked(on)
	if isDestroyed then return end
	state.menuLocked = (on == true)
	refreshVisuals()
end

local function ensureLoop()
	if isDestroyed or hbConn then return end
	hbConn = RunService.Heartbeat:Connect(function(dt)
		if isDestroyed then return end
		local r = root or (player.Character and player.Character:FindFirstChild("HumanoidRootPart"))
		local h = hum or (player.Character and player.Character:FindFirstChildOfClass("Humanoid"))
		if not r or not r.Parent or not h or h.Health <= 0 then return end

		if state.movingToSpot then
			local targetCf = getActiveMoveTarget()
			if targetCf then
				local dist = (r.Position - targetCf.Position).Magnitude
				if dist <= SPOT_ARRIVAL_TOLERANCE then
					state.movingToSpot = false
					state.activeFixedMoveKey = nil
					state.pendingFarTeleportCf = nil
					lastSafeCf = targetCf
					lastValidCf = targetCf
					refreshVisuals()
				else
					if dist >= FAR_SPOT_DIST_THRESHOLD then
						state.pendingFarTeleportCf = targetCf
					else
						snapRootToCFrame(targetCf)
					end
				end
				return
			else
				state.movingToSpot = false
				state.activeFixedMoveKey = nil
				state.pendingFarTeleportCf = nil
				refreshVisuals()
			end
		end

		if isAnchorEnforcingNow() then
			if (r.Position - lockedCf.Position).Magnitude > 0.05 or r.CFrame ~= lockedCf then
				snapRootToCFrame(lockedCf)
			end
			return
		end

		if state.antiTeleport then
			stepAntiTeleport(r, dt)
		end

		if state.keepPos then
			saveTimer = saveTimer + dt
			if saveTimer >= 0.2 then
				saveTimer = 0
				lastSafeCf = r.CFrame
			end
		end
	end)
end

local function stopLoopIfIdle()
	if state.keepPos or state.coordAnchor or state.movingToSpot or state.antiTeleport then return end
	if hbConn then
		pcall(function() hbConn:Disconnect() end)
		hbConn = nil
	end
end

local function addSpotAtCurrentPos()
	if isDestroyed then return end
	local r = root or (player.Character and player.Character:FindFirstChild("HumanoidRootPart"))
	if not r or not r.Parent then return end

	nextSpotSeq = nextSpotSeq + 1
	local idx = #spots + 1
	spots[idx] = {
		id = nextSpotSeq,
		name = "Spot " .. tostring(idx),
		cf = r.CFrame,
		marker = nil,
		locked = false,
	}
	createOrUpdateSpotMarker(idx, spots[idx])
	state.activeSpotDisplayIndex = idx
	spotIndexBox.Text = tostring(idx)
	refreshVisuals()
	if state.fullMenu then refreshSpotListUI() end
end

local function removeSpotAt(idx)
	if not idx or not spots[idx] or spots[idx].locked then return end
	destroySpotMarker(spots[idx])
	table.remove(spots, idx)

	if state.respawnAtSpotIndex == idx then
		state.respawnAtSpotIndex = nil
	elseif state.respawnAtSpotIndex and state.respawnAtSpotIndex > idx then
		state.respawnAtSpotIndex = state.respawnAtSpotIndex - 1
	end

	if #spots == 0 then
		state.activeSpotDisplayIndex = 1
		spotIndexBox.Text = "1"
	else
		state.activeSpotDisplayIndex = math.clamp(state.activeSpotDisplayIndex, 1, #spots)
		spotIndexBox.Text = tostring(state.activeSpotDisplayIndex)
	end
	refreshAllSpotMarkers()
	refreshVisuals()
	if state.fullMenu then refreshSpotListUI() end
	stopLoopIfIdle()
end

local function removeLatestOrSelectedSpot()
	if isDestroyed or #spots == 0 then return end
	local typedIdx = tonumber(string.match(spotIndexBox.Text or "", "%d+"))
	if typedIdx and spots[typedIdx] and not spots[typedIdx].locked then
		removeSpotAt(typedIdx)
	else
		for i = #spots, 1, -1 do
			if not spots[i].locked then
				removeSpotAt(i)
				break
			end
		end
	end
end

local function teleportToCFrame(targetCf, fixedKey)
	if isDestroyed or state.coordAnchor or not targetCf then return end

	local r = root or (player.Character and player.Character:FindFirstChild("HumanoidRootPart"))
	local h = hum or (player.Character and player.Character:FindFirstChildOfClass("Humanoid"))
	if not r or not r.Parent then return end

	-- 텔레포트 방지 UI는 켜진 상태로 유지하고 실제 되돌림만 약 3초간 일시 억제
	suppressAntiTeleport(ANTI_TP_SUPPRESS_SEC)

	state.activeFixedMoveKey = fixedKey
	state.movingToSpot = true
	ensureLoop()
	refreshVisuals()

	local dist = (r.Position - targetCf.Position).Magnitude
	if dist >= FAR_SPOT_DIST_THRESHOLD then
		state.pendingFarTeleportCf = targetCf
		if h then
			pcall(function()
				h:SetStateEnabled(Enum.HumanoidStateType.Dead, true)
				h.Health = 0
				h:ChangeState(Enum.HumanoidStateType.Dead)
			end)
		end
	else
		state.pendingFarTeleportCf = nil
		snapRootToCFrame(targetCf)
		state.movingToSpot = false
		state.activeFixedMoveKey = nil
		lastSafeCf = targetCf
		refreshVisuals()
		stopLoopIfIdle()
	end
end

local function goToSpotIndex(idx)
	if not idx or not spots[idx] or not spots[idx].cf then return end
	state.activeSpotDisplayIndex = idx
	spotIndexBox.Text = tostring(idx)
	teleportToCFrame(spots[idx].cf, nil)
end

local function goToFixedSpot(fixedKey)
	local fsp = findFixedSpotByKey(fixedKey)
	if not fsp then return end
	teleportToCFrame(fsp.cf, fixedKey)
end

local function goToSpotFromInput()
	local idx = tonumber(string.match(spotIndexBox.Text or "", "%d+"))
	goToSpotIndex(idx)
end

local function buildFixedSpotRow(order, fsp)
	local row = Instance.new("Frame")
	row.LayoutOrder = order
	row.Size = UDim2.new(1, -4, 0, 26)
	row.BackgroundColor3 = C_CARD
	row.BackgroundTransparency = 0.25
	row.BorderSizePixel = 0
	row.Active = false
	row.Parent = spotScroll
	Instance.new("UICorner", row).CornerRadius = UDim.new(0, 7)

	local accent = Instance.new("Frame")
	accent.Size = UDim2.new(0, 3, 1, -8)
	accent.Position = UDim2.fromOffset(4, 4)
	accent.BackgroundColor3 = C_LIGHT_GRAY
	accent.BorderSizePixel = 0
	accent.Active = false
	accent.Parent = row
	Instance.new("UICorner", accent).CornerRadius = UDim.new(1, 0)

	local nameLbl = cleanText(Instance.new("TextLabel"))
	nameLbl.Size = UDim2.new(1, -88, 1, 0)
	nameLbl.Position = UDim2.fromOffset(12, 0)
	nameLbl.BackgroundTransparency = 1
	nameLbl.Text = fsp.name
	nameLbl.TextColor3 = C_TEXT
	nameLbl.TextSize = 9
	nameLbl.Font = FONT_BOLD
	nameLbl.TextXAlignment = Enum.TextXAlignment.Left
	nameLbl.TextTruncate = Enum.TextTruncate.AtEnd
	nameLbl.Active = false
	nameLbl.Parent = row

	local hereRpBtn = cleanText(Instance.new("TextButton"))
	hereRpBtn.Size = UDim2.fromOffset(26, 18)
	hereRpBtn.Position = UDim2.new(1, -76, 0.5, -9)
	local isHereSelected = (state.respawnAtFixedKey == fsp.key)
	hereRpBtn.BackgroundColor3 = isHereSelected and C_GREEN or C_PANEL
	hereRpBtn.BorderSizePixel = 0
	hereRpBtn.Text = "RP"
	hereRpBtn.TextColor3 = isHereSelected and C_BLACK or C_TEXT
	hereRpBtn.TextSize = 8
	hereRpBtn.Font = FONT_BOLD
	hereRpBtn.AutoButtonColor = false
	hereRpBtn.Active = true
	hereRpBtn.Parent = row
	Instance.new("UICorner", hereRpBtn).CornerRadius = UDim.new(0, 5)

	hereRpBtn.Activated:Connect(function()
		if state.respawnAtFixedKey == fsp.key then
			state.respawnAtFixedKey = nil
		else
			state.respawnAtFixedKey = fsp.key
			state.respawnAtSpotIndex = nil
		end
		refreshAllSpotMarkers()
		refreshVisuals()
		refreshSpotListUI()
	end)

	local rowGoBtn = cleanText(Instance.new("TextButton"))
	rowGoBtn.Size = UDim2.fromOffset(42, 18)
	rowGoBtn.Position = UDim2.new(1, -46, 0.5, -9)
	rowGoBtn.BackgroundColor3 = state.coordAnchor and C_DARK_GRAY or C_ORANGE
	rowGoBtn.BorderSizePixel = 0
	rowGoBtn.Text = "GO"
	rowGoBtn.TextColor3 = state.coordAnchor and C_MUTED or C_BLACK
	rowGoBtn.TextSize = 8
	rowGoBtn.Font = FONT_BOLD
	rowGoBtn.AutoButtonColor = false
	rowGoBtn.Active = true
	rowGoBtn.Parent = row
	Instance.new("UICorner", rowGoBtn).CornerRadius = UDim.new(0, 5)

	rowGoBtn.Activated:Connect(function()
		goToFixedSpot(fsp.key)
	end)
end

refreshSpotListUI = function()
	if isDestroyed then return end
	for _, c in ipairs(spotScroll:GetChildren()) do
		if c:IsA("Frame") or c:IsA("TextLabel") then c:Destroy() end
	end

	local order = 0
	for _, fsp in ipairs(DEFAULT_FIXED_SPOTS) do
		order = order + 1
		buildFixedSpotRow(order, fsp)
	end

	for idx, sp in ipairs(spots) do
		order = order + 1
		local row = Instance.new("Frame")
		row.LayoutOrder = order
		row.Size = UDim2.new(1, -4, 0, 26)
		row.BackgroundColor3 = C_CARD
		row.BorderSizePixel = 0
		row.Active = false
		row.Parent = spotScroll
		Instance.new("UICorner", row).CornerRadius = UDim.new(0, 7)

		local numLbl = cleanText(Instance.new("TextLabel"))
		numLbl.Size = UDim2.fromOffset(20, 18)
		numLbl.Position = UDim2.fromOffset(4, 4)
		numLbl.BackgroundColor3 = C_PANEL
		numLbl.BorderSizePixel = 0
		numLbl.Text = tostring(idx)
		numLbl.TextColor3 = C_ORANGE
		numLbl.TextSize = 8
		numLbl.Font = FONT_BOLD
		numLbl.Active = false
		numLbl.Parent = row
		Instance.new("UICorner", numLbl).CornerRadius = UDim.new(0, 5)

		local nameBox = cleanText(Instance.new("TextBox"))
		nameBox.Size = UDim2.new(1, -106, 0, 18)
		nameBox.Position = UDim2.fromOffset(28, 4)
		nameBox.BackgroundColor3 = C_BLACK
		nameBox.BorderSizePixel = 0
		nameBox.Text = sp.name
		nameBox.PlaceholderText = "NAME"
		nameBox.PlaceholderColor3 = C_MUTED
		nameBox.TextColor3 = C_TEXT
		nameBox.TextSize = 8
		nameBox.Font = FONT_MED
		nameBox.ClearTextOnFocus = false
		nameBox.Active = true
		nameBox.Parent = row
		Instance.new("UICorner", nameBox).CornerRadius = UDim.new(0, 5)

		nameBox.FocusLost:Connect(function()
			local trimmed = string.match(nameBox.Text or "", "^%s*(.-)%s*$") or ""
			if trimmed == "" then
				trimmed = "Spot " .. tostring(idx)
			end
			sp.name = trimmed
			nameBox.Text = trimmed
			createOrUpdateSpotMarker(idx, sp)
			refreshVisuals()
		end)

		local hereRpBtn = cleanText(Instance.new("TextButton"))
		hereRpBtn.Size = UDim2.fromOffset(24, 18)
		hereRpBtn.Position = UDim2.new(1, -76, 0.5, -9)
		local isHereSelected = (state.respawnAtSpotIndex == idx)
		hereRpBtn.BackgroundColor3 = isHereSelected and C_GREEN or C_PANEL
		hereRpBtn.BorderSizePixel = 0
		hereRpBtn.Text = "RP"
		hereRpBtn.TextColor3 = isHereSelected and C_BLACK or C_TEXT
		hereRpBtn.TextSize = 8
		hereRpBtn.Font = FONT_BOLD
		hereRpBtn.AutoButtonColor = false
		hereRpBtn.Active = true
		hereRpBtn.Parent = row
		Instance.new("UICorner", hereRpBtn).CornerRadius = UDim.new(0, 5)

		hereRpBtn.Activated:Connect(function()
			if state.respawnAtSpotIndex == idx then
				state.respawnAtSpotIndex = nil
			else
				state.respawnAtSpotIndex = idx
				state.respawnAtFixedKey = nil
			end
			refreshAllSpotMarkers()
			refreshVisuals()
			refreshSpotListUI()
		end)

		local rowGoBtn = cleanText(Instance.new("TextButton"))
		rowGoBtn.Size = UDim2.fromOffset(28, 18)
		rowGoBtn.Position = UDim2.new(1, -49, 0.5, -9)
		rowGoBtn.BackgroundColor3 = state.coordAnchor and C_DARK_GRAY or C_ORANGE
		rowGoBtn.BorderSizePixel = 0
		rowGoBtn.Text = "GO"
		rowGoBtn.TextColor3 = state.coordAnchor and C_MUTED or C_BLACK
		rowGoBtn.TextSize = 8
		rowGoBtn.Font = FONT_BOLD
		rowGoBtn.AutoButtonColor = false
		rowGoBtn.Active = true
		rowGoBtn.Parent = row
		Instance.new("UICorner", rowGoBtn).CornerRadius = UDim.new(0, 5)

		rowGoBtn.Activated:Connect(function()
			goToSpotIndex(idx)
		end)

		local delBtn = cleanText(Instance.new("TextButton"))
		delBtn.Size = UDim2.fromOffset(18, 18)
		delBtn.Position = UDim2.new(1, -19, 0.5, -9)
		delBtn.BackgroundColor3 = C_RED_BTN
		delBtn.BorderSizePixel = 0
		delBtn.Text = "×"
		delBtn.TextColor3 = C_TEXT
		delBtn.TextSize = 9
		delBtn.Font = FONT_BOLD
		delBtn.AutoButtonColor = false
		delBtn.Active = true
		delBtn.Parent = row
		Instance.new("UICorner", delBtn).CornerRadius = UDim.new(0, 5)

		delBtn.Activated:Connect(function()
			removeSpotAt(idx)
		end)
	end
end

refreshVisuals = function()
	if isDestroyed then return end

	rotLockBtn.BackgroundColor3 = state.lockLandscape and C_ORANGE or C_DARK_GRAY
	rotLockBtn.TextColor3 = state.lockLandscape and C_BLACK or C_TEXT

	antiTpBtn.BackgroundColor3 = state.antiTeleport and C_ORANGE or C_DARK_GRAY
	antiTpBtn.TextColor3 = state.antiTeleport and C_BLACK or C_TEXT

	caBtn.Text = "PIN"
	caBtn.BackgroundColor3 = state.coordAnchor and C_ORANGE or C_DARK_GRAY
	caBtn.TextColor3 = state.coordAnchor and C_BLACK or C_TEXT

	local effectiveKeepPos = state.keepPos and (not state.movingToSpot)
	rpBtn.BackgroundColor3 = effectiveKeepPos and C_ORANGE or C_DARK_GRAY
	rpBtn.TextColor3 = effectiveKeepPos and C_BLACK or C_TEXT

	local typedIdx = tonumber(string.match(spotIndexBox.Text or "", "%d+"))
	local canGo = (not state.coordAnchor) and (typedIdx ~= nil) and (spots[typedIdx] ~= nil)
	goSpotBtn.BackgroundColor3 = canGo and C_ORANGE or C_DARK_GRAY
	goSpotBtn.TextColor3 = canGo and C_BLACK or C_MUTED

	pinMenuBtn.BackgroundColor3 = state.menuLocked and C_ORANGE or C_CARD
	pinMenuBtn.TextColor3 = state.menuLocked and C_BLACK or C_TEXT
	pinMenuBtn.Text = state.menuLocked and "PIN:ON" or "PIN:OFF"

	refreshCoordDisplay()
end

resetAllSettings = function()
	if isDestroyed then return end
	state.keepPos = false
	state.coordAnchor = false
	state.lockLandscape = true
	state.antiTeleport = true
	state.movingToSpot = false
	state.activeFixedMoveKey = nil
	state.pendingFarTeleportCf = nil
	state.respawnAtSpotIndex = nil
	state.respawnAtFixedKey = nil
	state.activeSpotDisplayIndex = 1
	lastSafeCf = nil
	lockedCf = nil
	lastValidCf = nil
	antiTpSuppressUntil = 0
	anchorGraceUntil = 0
	applyScreenRotationLock()
	clearAllSpotMarkers()
	table.clear(spots)
	nextSpotSeq = 0
	spotIndexBox.Text = "1"
	local r = root or (player.Character and player.Character:FindFirstChild("HumanoidRootPart"))
	if r then lastValidCf = r.CFrame end
	refreshVisuals()
	refreshSpotListUI()
	ensureLoop()
end

cleanup = function()
	if isDestroyed then return end
	isDestroyed = true
	state.keepPos = false
	state.coordAnchor = false
	state.lockLandscape = false
	state.antiTeleport = false
	state.menuLocked = false
	state.movingToSpot = false
	state.activeFixedMoveKey = nil
	state.pendingFarTeleportCf = nil
	state.respawnAtSpotIndex = nil
	state.respawnAtFixedKey = nil
	restoreScreenRotationLock()
	clearAllSpotMarkers()
	table.clear(spots)
	pcall(function() spotMarkerFolder:Destroy() end)
	if hbConn then
		pcall(function() hbConn:Disconnect() end)
		hbConn = nil
	end
	for _, c in ipairs(charConns) do pcall(function() c:Disconnect() end) end
	table.clear(charConns)
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	table.clear(conns)
	pcall(function() gui:Destroy() end)
end

track(rotLockBtn.Activated:Connect(function()
	state.lockLandscape = not state.lockLandscape
	applyScreenRotationLock()
	refreshVisuals()
end))

track(antiTpBtn.Activated:Connect(function()
	state.antiTeleport = not state.antiTeleport
	if state.antiTeleport then
		local r = root or (player.Character and player.Character:FindFirstChild("HumanoidRootPart"))
		lastValidCf = r and r.CFrame or nil
		antiTpSuppressUntil = 0
		ensureLoop()
	else
		lastValidCf = nil
		stopLoopIfIdle()
	end
	refreshVisuals()
end))

track(openFullMenuBtn.Activated:Connect(function()
	setFullMenuMode(not state.fullMenu)
end))

track(menuAddSpotBtn.Activated:Connect(addSpotAtCurrentPos))
track(menuDelSpotBtn.Activated:Connect(removeLatestOrSelectedSpot))

track(backToCompactBtn.Activated:Connect(function()
	setFullMenuMode(false)
end))

track(xMicroBtn.Activated:Connect(function()
	setMicroMode(true)
end))

do
	local downTime = 0
	local downPos = Vector3.zero
	local trackingTap = false

	track(microBtn.InputBegan:Connect(function(inp)
		if isDestroyed then return end
		if inp.UserInputType == Enum.UserInputType.Touch or inp.UserInputType == Enum.UserInputType.MouseButton1 then
			trackingTap = true
			microDidDrag = false
			downTime = os.clock()
			downPos = inp.Position
		end
	end))

	track(UserInputService.InputChanged:Connect(function(inp)
		if not trackingTap then return end
		if inp.UserInputType == Enum.UserInputType.Touch or inp.UserInputType == Enum.UserInputType.MouseMovement then
			if (inp.Position - downPos).Magnitude > 5 then
				microDidDrag = true
			end
		end
	end))

	track(UserInputService.InputEnded:Connect(function(inp)
		if not trackingTap then return end
		if inp.UserInputType == Enum.UserInputType.Touch or inp.UserInputType == Enum.UserInputType.MouseButton1 then
			trackingTap = false
			local now = os.clock()
			if microDidDrag or (now - downTime) > 0.6 then
				lastMicroTapTime = 0
				return
			end

			if lastMicroTapTime > 0 and (now - lastMicroTapTime) <= MICRO_DOUBLE_TAP_SEC then
				lastMicroTapTime = 0
				setMicroMode(false)
			else
				lastMicroTapTime = now
			end
		end
	end))
end

track(caBtn.Activated:Connect(function()
	state.coordAnchor = not state.coordAnchor
	if state.coordAnchor then
		state.movingToSpot = false
		state.activeFixedMoveKey = nil
		state.pendingFarTeleportCf = nil
		local r = root or (player.Character and player.Character:FindFirstChild("HumanoidRootPart"))
		lockedCf = r and r.CFrame or nil
		anchorGraceUntil = 0
		ensureLoop()
	else
		lockedCf = nil
		stopLoopIfIdle()
	end
	refreshVisuals()
	if state.fullMenu then refreshSpotListUI() end
end))

track(rpBtn.Activated:Connect(function()
	state.keepPos = not state.keepPos
	if state.keepPos then
		local r = root or (player.Character and player.Character:FindFirstChild("HumanoidRootPart"))
		if r then lastSafeCf = r.CFrame end
		ensureLoop()
	else
		stopLoopIfIdle()
	end
	refreshVisuals()
end))

track(addSpotBtn.Activated:Connect(addSpotAtCurrentPos))
track(delSpotBtn.Activated:Connect(removeLatestOrSelectedSpot))
track(goSpotBtn.Activated:Connect(goToSpotFromInput))

track(spotIndexBox:GetPropertyChangedSignal("Text"):Connect(function()
	refreshVisuals()
end))

track(pinMenuBtn.Activated:Connect(function()
	setMenuLocked(not state.menuLocked)
end))

track(resetBtn.Activated:Connect(resetAllSettings))
track(offBtn.Activated:Connect(cleanup))

local function bindDrag(targets, targetFrame, fallbackSize, isMicroTarget)
	local tracking = false
	local dragging = false
	local activeInput = nil
	local startInputPos = Vector3.zero
	local startFramePos = UDim2.new()

	for _, target in ipairs(targets) do
		track(target.InputBegan:Connect(function(inp)
			if isDestroyed or state.menuLocked or tracking then return end
			if inp.UserInputType == Enum.UserInputType.Touch or inp.UserInputType == Enum.UserInputType.MouseButton1 then
				tracking = true
				dragging = false
				activeInput = inp
				startInputPos = inp.Position
				startFramePos = targetFrame.Position
			end
		end))
	end

	track(UserInputService.InputChanged:Connect(function(inp)
		if isDestroyed or state.menuLocked or not tracking or inp ~= activeInput then return end
		if inp.UserInputType == Enum.UserInputType.Touch or inp.UserInputType == Enum.UserInputType.MouseMovement then
			local delta = inp.Position - startInputPos
			if not dragging and delta.Magnitude > 5 then
				dragging = true
			end
			if dragging then
				targetFrame.Position = UDim2.new(
					startFramePos.X.Scale,
					startFramePos.X.Offset + delta.X,
					startFramePos.Y.Scale,
					startFramePos.Y.Offset + delta.Y
				)
				clampFrameToScreen(targetFrame, fallbackSize)
				if isMicroTarget then
					microPos = targetFrame.Position
				else
					menuPos = targetFrame.Position
				end
			end
		end
	end))

	track(UserInputService.InputEnded:Connect(function(inp)
		if inp == activeInput then
			tracking = false
			dragging = false
			activeInput = nil
		end
	end))
end

bindDrag({ microFrame, microBtn, microInnerRing, microCenterCut }, microFrame, MICRO_SIZE, true)
bindDrag({
	mainFrame, compactGrid, topRow, caRpRow, spotActionRow, coordInfoBar, coordInfoLbl,
	fullMenuFrame, fullHeader, versionLabel, spotListSec, bottomRow,
}, mainFrame, UDim2.fromOffset(FULL_MENU_W, FULL_MENU_H), false)

local function bindCharacter(c)
	if isDestroyed then return end
	for _, x in ipairs(charConns) do pcall(function() x:Disconnect() end) end
	table.clear(charConns)
	char = c
	hum = c:WaitForChild("Humanoid", 10)
	root = c:WaitForChild("HumanoidRootPart", 10)
	lastValidCf = nil
	suppressAntiTeleport(ANTI_TP_SUPPRESS_SEC)
	refreshCoordDisplay()
	if not hum or not root then return end

	if state.respawnAtFixedKey then
		local fsp = findFixedSpotByKey(state.respawnAtFixedKey)
		if fsp and fsp.cf then
			local targetCf = fsp.cf
			task.defer(function()
				if not isDestroyed and state.respawnAtFixedKey ~= nil then
					snapRootToCFrame(targetCf)
					refreshCoordDisplay()
				end
			end)
			ensureLoop()
			return
		end
	end

	if state.respawnAtSpotIndex ~= nil and spots[state.respawnAtSpotIndex] and spots[state.respawnAtSpotIndex].cf then
		local targetCf = spots[state.respawnAtSpotIndex].cf
		task.defer(function()
			if not isDestroyed and state.respawnAtSpotIndex ~= nil then
				snapRootToCFrame(targetCf)
				refreshCoordDisplay()
			end
		end)
		ensureLoop()
		return
	end

	if state.movingToSpot and state.pendingFarTeleportCf then
		local farCf = state.pendingFarTeleportCf
		state.pendingFarTeleportCf = nil
		task.defer(function()
			if not isDestroyed and state.movingToSpot then
				snapRootToCFrame(farCf)
				state.movingToSpot = false
				state.activeFixedMoveKey = nil
				lastSafeCf = farCf
				refreshVisuals()
				stopLoopIfIdle()
			end
		end)
		ensureLoop()
		return
	end

	if state.coordAnchor then
		lockedCf = root.CFrame
		lastValidCf = root.CFrame
		anchorGraceUntil = os.clock() + ANCHOR_RESPAWN_GRACE_SEC
		ensureLoop()
		return
	end

	if state.keepPos and not state.movingToSpot and lastSafeCf then
		local safeCf = lastSafeCf
		task.defer(function()
			if not isDestroyed and state.keepPos and not state.movingToSpot and safeCf then
				snapRootToCFrame(safeCf)
				refreshCoordDisplay()
			end
		end)
		ensureLoop()
		return
	end

	lastValidCf = root.CFrame
	if state.antiTeleport then ensureLoop() end
end

track(RunService.Heartbeat:Connect(function(dt)
	if isDestroyed then return end
	coordTimer = coordTimer + dt
	if coordTimer >= 0.15 then
		coordTimer = 0
		if not state.micro and not state.fullMenu then
			refreshCoordDisplay()
		end
	end
end))

if player.Character then task.spawn(bindCharacter, player.Character) end
track(player.CharacterAdded:Connect(function(c)
	task.spawn(bindCharacter, c)
end))

track(player.AncestryChanged:Connect(function(_, parent)
	if not parent then cleanup() end
end))

applyScreenRotationLock()
applyViewMode()
refreshVisuals()
if state.antiTeleport then ensureLoop() end
