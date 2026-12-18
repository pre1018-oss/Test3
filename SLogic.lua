local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local TextChatService = game:GetService("TextChatService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")
local Stats = game:GetService("Stats")
local Workspace = game:GetService("Workspace")

local player = Players.LocalPlayer
if not player then return end

local G = (type(getgenv) == "function" and getgenv()) or _G
local UI = G.ValentineUI
if not UI or not UI.Refs then
	warn("[Valentine_Logic] ValentineUI not found. Run UI script first.")
	return
end

if G.ValentineLogic and G.ValentineLogic.Destroy then
	pcall(function() G.ValentineLogic.Destroy() end)
end

local R = UI.Refs
local C = UI.Colors
local L = UI.Layout

local PLAYER_COLOR_PALETTE = {
	Color3.fromRGB(100, 210, 255), Color3.fromRGB(125, 240, 165), Color3.fromRGB(255, 214, 102),
	Color3.fromRGB(255, 138, 128), Color3.fromRGB(198, 156, 255), Color3.fromRGB(255, 179, 102),
	Color3.fromRGB(115, 232, 222), Color3.fromRGB(255, 148, 214), Color3.fromRGB(178, 224, 118),
	Color3.fromRGB(146, 178, 255),
}

local ALERT_DURATION = 5.0
local AUTO_PICKUP_RADIUS = 14
local MAX_LOG_ENTRIES = 80
local MAX_CHAT_LOGS = 350
local ATTACKER_MEMORY_SEC = 12.0

local LOADER_SCRIPT = [=[local urls = {
	"https://pastebin.com/raw/78F16gPy",
	"https://pastebin.com/raw/awXHZ4nb",
	"https://pastebin.com/raw/NNhe87Xn",
}

for _, url in ipairs(urls) do
	local ok, src = pcall(function() return game:HttpGet(url) end)
	if ok and type(src) == "string" and #src > 0 then
		local fn, loadErr = loadstring(src)
		if fn then
			task.spawn(function()
				local runOk, runErr = pcall(fn)
				if not runOk then warn("[Loader Run Error]", url, runErr) end
			end)
		else
			warn("[Loader Compile Error]", url, loadErr)
		end
	else
		warn("[Loader Fetch Error]", url, src)
	end
end]=]

local isDestroyed = false
local expanded = false
local activeMainTab = "HUB"
local autoPickupEnabled = false
local activeInspectUid = nil
local logFilter = "ALL"
local chatFilters = { CHAT = false, DM = false }
local chatSearchQuery = ""
local chatPlayerFilterUids = {}
local chatPlayerPickerOpen = false
local expandedChatIds = {}
local chatSeq = 0
local combatSearchQuery = ""
local activeTween = nil
local tweenToken = 0
local joinSeq = 0
local alertQueue = {}
local activeAlert = nil
local chatLogs = {}
local chatSeenKeys = {}
local playerColorCache = {}
local hasUnreadDm = false
local promptDebounce = {}
local thumbCache = {}
local thumbFetching = {}
local playerRecords = {}
local selectedUids = {}
local preAddedUids = {}
local seenUserIds = {}
local charDeathConns = {}
local lastAttackerByVictim = {}
local lastKillCreditAt = {}
local searchQuery = ""
local buttonFlashTokens = {}
local isResolvingPreAdd = false
local conns = {}

local function trackConn(c)
	table.insert(conns, c)
	return c
end

local function copyText(txt)
	local okCopy = false
	pcall(function()
		if type(setclipboard) == "function" then
			setclipboard(txt); okCopy = true
		elseif type(toclipboard) == "function" then
			toclipboard(txt); okCopy = true
		end
	end)
	return okCopy
end

local function flashButton(btn, baseBg, baseFg, duration)
	local token = (buttonFlashTokens[btn] or 0) + 1
	buttonFlashTokens[btn] = token
	btn.BackgroundColor3 = C.ORANGE
	btn.TextColor3 = C.BLACK
	task.delay(duration or 0.35, function()
		if not isDestroyed and buttonFlashTokens[btn] == token and btn and btn.Parent then
			btn.BackgroundColor3 = baseBg
			btn.TextColor3 = baseFg
		end
	end)
end

local function trimFront(str, maxLen)
	str = tostring(str or "")
	if #str <= maxLen then return str end
	return "..." .. string.sub(str, #str - (maxLen - 3) + 1)
end

local function formatClock(ts)
	if not ts then return "N/A" end
	local ok, out = pcall(function() return os.date("%H:%M:%S", ts) end)
	return (ok and out) or "N/A"
end

local function formatDuration(seconds)
	if seconds == nil then return "N/A" end
	local s = math.max(0, math.floor(seconds))
	local m = math.floor(s / 60)
	local h = math.floor(m / 60)
	if h > 0 then return string.format("%dh %dm", h, m % 60) end
	return string.format("%dm %ds", m, s % 60)
end

local function getPlayerColor(uid, sender)
	local key = (uid and uid > 0) and ("u:" .. tostring(uid)) or ("s:" .. string.lower(tostring(sender or "")))
	if playerColorCache[key] then return playerColorCache[key] end
	local hash = 2166136261
	for i = 1, #key do
		hash = bit32.bxor(hash, string.byte(key, i))
		hash = (hash * 16777619) % 4294967296
	end
	local color = PLAYER_COLOR_PALETTE[(hash % #PLAYER_COLOR_PALETTE) + 1]
	playerColorCache[key] = color
	return color
end

local function resolveTargetToUserId(raw)
	local s = tostring(raw or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("^@", "")
	if s == "" then return nil, nil, "EMPTY" end
	local digits = s:match("^%d+$")
	if digits then
		local uid = tonumber(digits)
		if not uid or uid <= 0 then return nil, nil, "INVALID ID" end
		return uid, nil, nil
	end
	local ok, uid = pcall(function() return Players:GetUserIdFromNameAsync(s) end)
	if ok and uid and tonumber(uid) and tonumber(uid) > 0 then
		return tonumber(uid), s, nil
	end
	return nil, nil, "NOT FOUND"
end

local function stripRichText(raw)
	local s = tostring(raw or "")
	if s == "" then return "" end
	local hasFullTrans = string.find(string.lower(s), "transparency%s*=%s*['\"]?1%.?0?['\"]?") ~= nil
	s = s:gsub("<%s*br%s*/?%s*>", " "):gsub("</?%s*font[^>]*>", ""):gsub("</?%s*mark[^>]*>", ""):gsub("</?%s*[buis][^>]*>", ""):gsub("<[^>]+>", "")
	s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&"):gsub("&quot;", '"'):gsub("^%s+", ""):gsub("%s+$", "")
	if hasFullTrans and #s <= 4 then return "" end
	if string.find(string.lower(s), "transparency=", 1, true) or string.find(string.lower(s), "rbxasset://fonts", 1, true) then return "" end
	return s
end

local function isOwnUi(inst)
	if not inst then return false end
	local ok, full = pcall(function() return inst:GetFullName() end)
	if not ok or not full then return false end
	return string.find(full, "ValentineDmTestDock", 1, true) ~= nil
		or string.find(full, "ValentineMenuGui", 1, true) ~= nil
		or string.find(full, "ValentineLogoToggle", 1, true) ~= nil
		or string.find(full, "ValentineMacDock", 1, true) ~= nil
end

local function isClockOrBadgeText(s)
	s = tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")
	return s == "" or s:match("^%d+$") or s:match("^%d%d?:%d%d(:%d%d)?$") or s:match("^%d+/%d+$")
end

local function addCombatRow(rec, kind, counterpart, detail)
	table.insert(rec.combatRows, 1, {
		time = formatClock(os.time()), kind = kind, counterpart = counterpart or "N/A", detail = detail or "",
	})
	if #rec.combatRows > MAX_LOG_ENTRIES then table.remove(rec.combatRows) end
end

local function readLeaderboardKills(plr)
	if not plr then return nil end
	local ls = plr:FindFirstChild("leaderstats")
	if not ls then return nil end
	for _, child in ipairs(ls:GetChildren()) do
		if child:IsA("IntValue") or child:IsA("NumberValue") then
			local n = string.lower(child.Name)
			if n == "ko" or n == "kills" or n == "kill" or string.find(n, "kill", 1, true) then
				return tonumber(child.Value) or 0
			end
		end
	end
	return nil
end

local refreshCenterAlert = function()
	if activeAlert then
		R.centerBtn.BackgroundTransparency = L.DOCK_TRANSPARENCY
		R.centerBtn.BackgroundColor3 = C.BLACK
		R.centerBtn.TextColor3 = activeAlert.color or C.ORANGE
		R.centerBtn.Text = activeAlert.text
	else
		R.centerBtn.BackgroundTransparency = 1
		R.centerBtn.BackgroundColor3 = C.BLACK
		R.centerBtn.TextColor3 = C.GRAY
		R.centerBtn.Text = "none"
	end
end

local function enqueueAlert(text, color)
	table.insert(alertQueue, { text = text, color = color or C.ORANGE, expiresAt = 0 })
	if not activeAlert then
		local item = table.remove(alertQueue, 1)
		item.expiresAt = os.clock() + ALERT_DURATION
		activeAlert = item
		refreshCenterAlert()
	end
end

local function enqueueSelectedAlert(uid, text, color)
	if selectedUids[uid] then enqueueAlert(text, color) end
end

local function syncHubBadges()
	R.hubChatBtn.Text = hasUnreadDm and "CHAT  •" or "CHAT"
	R.hubChatBtn.TextColor3 = hasUnreadDm and C.ORANGE or C.WHITE
end

local function normalizeChatKey(kind, uid, sender, text)
	local actorKey = (uid and uid > 0) and tostring(uid) or string.lower(tostring(sender or ""))
	return tostring(kind or "CHAT") .. "\0" .. actorKey .. "\0" .. tostring(text or "")
end

local function parseExplicitSenderBody(raw)
	local s = stripRichText(raw)
	if s == "" or isClockOrBadgeText(s) or s:match("^%d%d?:%d%d") then return nil, nil end
	local sender, body = s:match("^%[?([^%]:]+)%]?%s*:%s*(.+)$")
	if not sender or not body then return nil, nil end
	sender = sender:gsub("^%s+", ""):gsub("%s+$", "")
	body = body:gsub("^%s+", ""):gsub("%s+$", "")
	if sender == "" or body == "" or #sender > 32 or isClockOrBadgeText(sender) or isClockOrBadgeText(body) then return nil, nil end
	return sender, body
end

local refreshChatView
local function pushPlayerMessage(rawText, uid, senderName, kindOverride)
	local kind = (kindOverride == "DM") and "DM" or "CHAT"
	local cleanText = stripRichText(rawText)
	if cleanText == "" or isClockOrBadgeText(cleanText) then return end
	local resolvedUid = tonumber(uid) or 0
	local sender = stripRichText(senderName or "")
	if resolvedUid > 0 then
		local plr = Players:GetPlayerByUserId(resolvedUid)
		if sender == "" then sender = plr and plr.DisplayName or tostring(resolvedUid) end
		local pSender, pBody = parseExplicitSenderBody(cleanText)
		if pBody and (pSender == sender or (plr and (pSender == plr.Name or pSender == plr.DisplayName))) then cleanText = pBody end
	else
		local pSender, pBody = parseExplicitSenderBody(cleanText)
		if not pSender or not pBody then return end
		sender = pSender; cleanText = pBody
		local matched = Players:FindFirstChild(sender)
		if matched then resolvedUid = matched.UserId; sender = matched.DisplayName end
	end
	if sender == "" or cleanText == "" then return end
	local key = normalizeChatKey(kind, resolvedUid, sender, cleanText)
	if chatSeenKeys[key] then return end
	chatSeenKeys[key] = true
	chatSeq += 1
	table.insert(chatLogs, 1, {
		id = chatSeq, time = formatClock(os.time()), userId = resolvedUid, sender = sender,
		text = cleanText, kind = kind, color = getPlayerColor(resolvedUid, sender),
	})
	if #chatLogs > MAX_CHAT_LOGS then
		local removed = table.remove(chatLogs)
		if removed then
			expandedChatIds[removed.id] = nil
			chatSeenKeys[normalizeChatKey(removed.kind, removed.userId, removed.sender, removed.text)] = nil
		end
	end
	if kind == "DM" and resolvedUid ~= player.UserId then
		hasUnreadDm = true
		syncHubBadges()
		R.dmPopup.Visible = true
		enqueueAlert(string.format("DM %s", sender), C.ORANGE)
	end
	if refreshChatView and expanded and activeMainTab == "CHAT" then refreshChatView() end
end

local function pruneInvalidChatLogs()
	for i = #chatLogs, 1, -1 do
		local item = chatLogs[i]
		if not item or item.kind == "SYS" or isClockOrBadgeText(item.text) or isClockOrBadgeText(item.sender) then
			if item then
				expandedChatIds[item.id] = nil
				chatSeenKeys[normalizeChatKey(item.kind, item.userId, item.sender, item.text)] = nil
			end
			table.remove(chatLogs, i)
		else
			item.color = getPlayerColor(item.userId, item.sender)
		end
	end
end

local function scanChatGuiRoot(root)
	if not root then return end
	for _, desc in ipairs(root:GetDescendants()) do
		if desc:IsA("TextLabel") and desc.Visible and desc.TextTransparency < 0.85 and not isOwnUi(desc) then
			local n, anc = string.lower(desc.Name), string.lower(desc:GetFullName())
			local isChatArea = string.find(anc, "experiencechat", 1, true) or string.find(anc, "chatscroll", 1, true)
				or string.find(anc, "bubblechat", 1, true) or string.find(anc, "defaultchatsystem", 1, true)
			local isJunk = string.find(n, "channel", 1, true) or string.find(n, "badge", 1, true) or string.find(n, "unread", 1, true)
				or string.find(n, "count", 1, true) or string.find(n, "time", 1, true) or string.find(n, "clock", 1, true) or string.find(n, "placeholder", 1, true)
			if isChatArea and not isJunk then
				local sender, body = parseExplicitSenderBody(desc.Text)
				if sender and body and #body <= 400 then pushPlayerMessage(body, 0, sender, "CHAT") end
			end
		end
	end
end

local function syncGameChatFeed()
	pcall(function() scanChatGuiRoot(player:FindFirstChild("PlayerGui")) end)
	pcall(function() scanChatGuiRoot(game:GetService("CoreGui")) end)
end

local function preAddPlayerByUserId(uid, knownName)
	if not uid or uid <= 0 then return nil end
	selectedUids[uid] = true
	if Players:GetPlayerByUserId(uid) then
		preAddedUids[uid] = nil
		return playerRecords[uid]
	end
	local existing = playerRecords[uid]
	if existing then
		preAddedUids[uid] = true
		if knownName and knownName ~= "" then existing.name = knownName; existing.displayName = knownName end
		return existing
	end
	joinSeq += 1
	preAddedUids[uid] = true
	local rec = {
		userId = uid, name = knownName or tostring(uid), displayName = knownName or ("@" .. tostring(uid)),
		online = false, preAdded = true, joinOrder = joinSeq, combatRows = {},
	}
	playerRecords[uid] = rec
	return rec
end

local function recordPlayer(plr, online, isInitialRoster)
	if not plr then return end
	local uid = plr.UserId
	local nowWall, nowClock = os.time(), os.clock()
	local prev = playerRecords[uid]
	seenUserIds[uid] = true
	if not prev then
		joinSeq += 1
		local initial = (isInitialRoster == true)
		prev = {
			userId = uid, name = plr.Name or tostring(uid), displayName = plr.DisplayName or (plr.Name or tostring(uid)),
			online = online, preAdded = false, joinOrder = joinSeq,
			joinedAtWall = initial and nil or nowWall, joinedAtClock = initial and nil or nowClock,
			accumulatedPlaySec = initial and nil or 0, lastKills = readLeaderboardKills(plr),
			sessionKills = 0, deaths = 0, combatRows = {},
		}
		playerRecords[uid] = prev
		if not initial and online then enqueueSelectedAlert(uid, string.format("%s JOINED", prev.displayName), C.ONLINE) end
	else
		local wasPreAdded = (prev.preAdded == true)
		prev.name = plr.Name or prev.name
		prev.displayName = plr.DisplayName or prev.displayName
		if online and not prev.online then
			joinSeq += 1
			prev.joinOrder = joinSeq; prev.online = true; prev.preAdded = false
			prev.joinedAtWall = nowWall; prev.joinedAtClock = nowClock; prev.leftAtWall = nil
			prev.accumulatedPlaySec = prev.accumulatedPlaySec or 0
			prev.sessionKills = prev.sessionKills or 0; prev.deaths = prev.deaths or 0; prev.combatRows = prev.combatRows or {}
			local lbKills = readLeaderboardKills(plr)
			if lbKills ~= nil then prev.lastKills = lbKills end
			preAddedUids[uid] = nil
			if wasPreAdded or selectedUids[uid] then enqueueAlert(string.format("%s JOINED", prev.displayName), C.ONLINE) end
		elseif (not online) and prev.online then
			prev.online = false; prev.leftAtWall = nowWall
			if prev.joinedAtClock ~= nil then
				prev.accumulatedPlaySec = (prev.accumulatedPlaySec or 0) + math.max(0, nowClock - prev.joinedAtClock)
			end
			enqueueSelectedAlert(uid, string.format("%s LEFT", prev.displayName), C.DANGER)
		end
	end
end

local function getPlaySeconds(rec)
	if rec.preAdded or (rec.accumulatedPlaySec == nil and rec.joinedAtClock == nil) then return nil end
	local base = rec.accumulatedPlaySec or 0
	if rec.online and rec.joinedAtClock ~= nil then base += math.max(0, os.clock() - rec.joinedAtClock) end
	return base
end

local function recordKillEvent(killerUid, victimRec, detailText)
	if not killerUid or not victimRec or killerUid == victimRec.userId then return end
	local now = os.clock()
	if (lastKillCreditAt[victimRec.userId] or 0) > (now - 0.8) then return end
	lastKillCreditAt[victimRec.userId] = now + 0.8
	local killerRec = playerRecords[killerUid]
	local victimTag = string.format("%s (@%s)", victimRec.displayName, victimRec.name)
	local detail = detailText or "Eliminated"
	if killerRec and not killerRec.preAdded then
		killerRec.sessionKills = (killerRec.sessionKills or 0) + 1
		local liveKiller = Players:GetPlayerByUserId(killerUid)
		local lbKills = liveKiller and readLeaderboardKills(liveKiller) or nil
		if lbKills ~= nil then killerRec.lastKills = math.max(killerRec.lastKills or lbKills, lbKills)
		elseif killerRec.lastKills ~= nil then killerRec.lastKills += 1 end
		addCombatRow(killerRec, "KILL", victimTag, detail)
		enqueueSelectedAlert(killerUid, string.format("%s KILLED %s", killerRec.displayName, victimRec.displayName), C.ORANGE)
	end
	if not victimRec.preAdded then
		victimRec.deaths = (victimRec.deaths or 0) + 1
		local killerTag = killerRec and string.format("%s (@%s)", killerRec.displayName, killerRec.name) or ("ID " .. tostring(killerUid))
		addCombatRow(victimRec, "DEATH", killerTag, detail)
		enqueueSelectedAlert(victimRec.userId, string.format("%s DIED", victimRec.displayName), C.DANGER)
	end
end

local function setRecentAttacker(victimUid, attackerPlr)
	if not victimUid or not attackerPlr or not attackerPlr:IsA("Player") or attackerPlr.UserId == victimUid then return end
	recordPlayer(attackerPlr, true, false)
	lastAttackerByVictim[victimUid] = { attackerUid = attackerPlr.UserId, at = os.clock() }
end

local function getRecentAttackerUid(victimUid, hum)
	local creator = hum and hum:FindFirstChild("creator")
	local creatorVal = creator and creator.Value
	if typeof(creatorVal) == "Instance" and creatorVal:IsA("Player") and creatorVal.UserId ~= victimUid then
		return creatorVal.UserId, "Creator tag"
	end
	local entry = lastAttackerByVictim[victimUid]
	if entry and (os.clock() - entry.at) <= ATTACKER_MEMORY_SEC and entry.attackerUid ~= victimUid then
		return entry.attackerUid, "Hit -> Self-destruct"
	end
	return nil, nil
end

local function syncLeaderboardKillsForPlayer(plr)
	if not plr then return end
	recordPlayer(plr, true, false)
	local rec = playerRecords[plr.UserId]
	if not rec or rec.preAdded then return end
	local lbKills = readLeaderboardKills(plr)
	if lbKills == nil then return end
	if rec.lastKills ~= nil and lbKills > rec.lastKills then
		local delta = lbKills - rec.lastKills
		rec.lastKills = lbKills
		local creditedRecently = false
		for victimUid, t in pairs(lastKillCreditAt) do
			if victimUid ~= plr.UserId and t > os.clock() then creditedRecently = true; break end
		end
		if not creditedRecently then
			rec.sessionKills = (rec.sessionKills or 0) + delta
			addCombatRow(rec, "KILL", string.format("+%d Leaderboard", delta), "Sync")
		end
	else
		rec.lastKills = lbKills
	end
end

local function bindCharacterDeathTracker(plr)
	if charDeathConns[plr.UserId] then
		pcall(function() charDeathConns[plr.UserId]:Disconnect() end)
		charDeathConns[plr.UserId] = nil
	end
	local function hookChar(char)
		local cList = {}
		local function trackCreator(inst)
			if inst and inst.Name == "creator" and inst:IsA("ObjectValue") then
				local v = inst.Value
				if typeof(v) == "Instance" and v:IsA("Player") then setRecentAttacker(plr.UserId, v) end
				table.insert(cList, inst:GetPropertyChangedSignal("Value"):Connect(function()
					local nv = inst.Value
					if typeof(nv) == "Instance" and nv:IsA("Player") then setRecentAttacker(plr.UserId, nv) end
				end))
			end
		end
		for _, d in ipairs(char:GetDescendants()) do trackCreator(d) end
		table.insert(cList, char.DescendantAdded:Connect(trackCreator))
		local hum = char:WaitForChild("Humanoid", 10)
		if not hum then return end
		local lastHealth = hum.Health
		table.insert(cList, hum.HealthChanged:Connect(function(newHealth)
			if newHealth < lastHealth then
				local creator = hum:FindFirstChild("creator")
				local v = creator and creator.Value
				if typeof(v) == "Instance" and v:IsA("Player") then setRecentAttacker(plr.UserId, v) end
			end
			lastHealth = newHealth
		end))
		local handled = false
		table.insert(cList, hum.Died:Connect(function()
			if handled then return end; handled = true
			recordPlayer(plr, true, false)
			local victimRec = playerRecords[plr.UserId]
			if not victimRec then return end
			local killerUid, detail = getRecentAttackerUid(plr.UserId, hum)
			if not killerUid then task.wait(0.15); killerUid, detail = getRecentAttackerUid(plr.UserId, hum) end
			if killerUid then
				recordKillEvent(killerUid, victimRec, detail)
				lastAttackerByVictim[plr.UserId] = nil
			else
				victimRec.deaths = (victimRec.deaths or 0) + 1
				addCombatRow(victimRec, "DEATH", "Self / Environment", "No attacker")
				enqueueSelectedAlert(victimRec.userId, string.format("%s DIED", victimRec.displayName), C.DANGER)
			end
			for _, c in ipairs(cList) do pcall(function() c:Disconnect() end) end
			table.clear(cList)
		end))
		charDeathConns[plr.UserId] = { Disconnect = function()
			for _, c in ipairs(cList) do pcall(function() c:Disconnect() end) end
			table.clear(cList)
		end }
	end
	if plr.Character then task.spawn(hookChar, plr.Character) end
	trackConn(plr.CharacterAdded:Connect(hookChar))
end

for _, plr in ipairs(Players:GetPlayers()) do
	recordPlayer(plr, true, true)
	bindCharacterDeathTracker(plr)
end

local function refreshCountBar()
	local nowCount = #Players:GetPlayers()
	local totalCount, selCount = 0, 0
	for _ in pairs(seenUserIds) do totalCount += 1 end
	for _, on in pairs(selectedUids) do if on then selCount += 1 end end
	R.countLbl.Text = string.format("NOW: %d   TOTAL: %d   SEL: %d", nowCount, totalCount, selCount)
end

local function countActivePlayerFilters()
	local n = 0
	for _, on in pairs(chatPlayerFilterUids) do if on then n += 1 end end
	return n
end

local function rebuildChatPlayerPicker()
	for _, child in ipairs(R.chatPlayerPicker:GetChildren()) do
		if child:IsA("TextButton") then child:Destroy() end
	end
	local list = {}
	for _, rec in pairs(playerRecords) do table.insert(list, rec) end
	table.sort(list, function(a, b)
		if (a.online == true) ~= (b.online == true) then return a.online == true end
		return string.lower(a.displayName) < string.lower(b.displayName)
	end)
	local w = math.max(180, R.chatPlayerPicker.AbsoluteSize.X - 12)
	R.pickerGrid.CellSize = UDim2.fromOffset(math.floor((w - 4) * 0.5), 22)
	for i, rec in ipairs(list) do
		local active = chatPlayerFilterUids[rec.userId] == true
		local btn = UI.StyleText(Instance.new("TextButton"), active and C.BLACK or getPlayerColor(rec.userId, rec.displayName))
		btn.LayoutOrder = i; btn.BackgroundColor3 = active and C.ORANGE or C.BLACK
		btn.Text = (active and "✓ " or "") .. rec.displayName; btn.TextSize = 8; btn.Font = Enum.Font.GothamBold
		btn.TextTruncate = Enum.TextTruncate.AtEnd; btn.ZIndex = 21; btn.Parent = R.chatPlayerPicker
		Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 5)
		btn.Activated:Connect(function()
			chatPlayerFilterUids[rec.userId] = (not active) or nil
			rebuildChatPlayerPicker(); refreshChatView()
		end)
	end
	R.chatPlayerPicker.CanvasSize = UDim2.fromOffset(0, math.ceil(#list * 0.5) * 26 + 8)
end

refreshChatView = function()
	pruneInvalidChatLogs()
	local pCount = countActivePlayerFilters()
	R.chatPlayerFilterBtn.Text = (pCount > 0) and string.format("PLAYERS (%d)", pCount) or "PLAYERS"
	R.chatPlayerFilterBtn.BackgroundColor3 = (pCount > 0) and C.ORANGE or C.PANEL
	R.chatPlayerFilterBtn.TextColor3 = (pCount > 0) and C.BLACK or C.WHITE
	local isAll = (not chatFilters.CHAT) and (not chatFilters.DM) and (pCount == 0)
	R.chatAllBtn.BackgroundColor3 = isAll and C.ORANGE or C.BLACK; R.chatAllBtn.TextColor3 = isAll and C.BLACK or C.GRAY
	R.chatMsgBtn.BackgroundColor3 = chatFilters.CHAT and C.ORANGE or C.BLACK; R.chatMsgBtn.TextColor3 = chatFilters.CHAT and C.BLACK or C.GRAY
	R.chatDmBtn.BackgroundColor3 = chatFilters.DM and C.ORANGE or C.BLACK; R.chatDmBtn.TextColor3 = chatFilters.DM and C.BLACK or C.GRAY

	for _, item in ipairs(chatLogs) do
		if item.kind == "DM" then
			R.dmPopupTitle.Text = string.format("DM · %s (%s)", item.sender, item.time)
			R.dmPopupBody.Text = item.text ~= "" and item.text or "(no text)"
			break
		end
	end
	for _, child in ipairs(R.dmScroll:GetChildren()) do
		if child ~= R.dmEmptyLbl and (child:IsA("Frame") or child:IsA("TextLabel")) then child:Destroy() end
	end
	local kindActive = chatFilters.CHAT or chatFilters.DM
	local q = string.lower(string.match(chatSearchQuery or "", "^%s*(.-)%s*$") or "")
	local filtered = {}
	for _, item in ipairs(chatLogs) do
		local okKind = (not kindActive) or (chatFilters[item.kind] == true)
		local okPlayer = (pCount == 0) or (item.userId > 0 and chatPlayerFilterUids[item.userId] == true)
		local okQuery = (q == "") or string.find(string.lower(item.sender), q, 1, true) or string.find(string.lower(item.text), q, 1, true) or string.find(string.lower(item.time), q, 1, true)
		if okKind and okPlayer and okQuery then table.insert(filtered, item) end
	end
	local availW, totalH = math.max(200, R.dmScroll.AbsoluteSize.X - 16), 8
	for i, item in ipairs(filtered) do
		local isExp = expandedChatIds[item.id] == true
		local rowH = isExp and 54 or 24
		local row = Instance.new("Frame")
		row.LayoutOrder = i; row.Position = UDim2.fromOffset(4, totalH - 4); row.Size = UDim2.new(1, -12, 0, rowH)
		row.BackgroundColor3 = (i % 2 == 1) and C.PANEL or C.BLACK; row.BorderSizePixel = 0; row.ZIndex = 8; row.Parent = R.dmScroll
		Instance.new("UICorner", row).CornerRadius = UDim.new(0, 5)
		if item.kind == "DM" then UI.AddBorder(row, C.ORANGE, 0.35) end
		local timeLbl = UI.StyleText(Instance.new("TextLabel"), C.GRAY)
		timeLbl.Position = UDim2.fromOffset(6, 3); timeLbl.Size = UDim2.fromOffset(48, 16); timeLbl.BackgroundTransparency = 1
		timeLbl.Text = item.time; timeLbl.TextSize = 8; timeLbl.Font = Enum.Font.GothamMedium; timeLbl.TextXAlignment = Enum.TextXAlignment.Left; timeLbl.ZIndex = 9; timeLbl.Parent = row
		local senderLbl = UI.StyleText(Instance.new("TextLabel"), item.color or getPlayerColor(item.userId, item.sender))
		senderLbl.Position = UDim2.fromOffset(56, 3); senderLbl.Size = UDim2.fromOffset(78, 16); senderLbl.BackgroundTransparency = 1
		senderLbl.Text = (item.kind == "DM") and ("DM " .. item.sender) or item.sender; senderLbl.TextSize = 8; senderLbl.Font = Enum.Font.GothamBold
		senderLbl.TextTruncate = Enum.TextTruncate.AtEnd; senderLbl.TextXAlignment = Enum.TextXAlignment.Left; senderLbl.ZIndex = 9; senderLbl.Parent = row
		local bodyLbl = UI.StyleText(Instance.new("TextLabel"), C.WHITE)
		bodyLbl.Position = UDim2.fromOffset(138, 3); bodyLbl.Size = UDim2.new(1, -144, 0, isExp and 46 or 16); bodyLbl.BackgroundTransparency = 1
		bodyLbl.Text = item.text; bodyLbl.TextSize = 8; bodyLbl.Font = Enum.Font.GothamMedium; bodyLbl.TextWrapped = isExp
		bodyLbl.TextTruncate = isExp and Enum.TextTruncate.None or Enum.TextTruncate.AtEnd; bodyLbl.TextXAlignment = Enum.TextXAlignment.Left
		bodyLbl.TextYAlignment = isExp and Enum.TextYAlignment.Top or Enum.TextYAlignment.Center; bodyLbl.ZIndex = 9; bodyLbl.Parent = row
		local clickBtn = Instance.new("TextButton")
		clickBtn.Size = UDim2.fromScale(1, 1); clickBtn.BackgroundTransparency = 1; clickBtn.Text = ""; clickBtn.ZIndex = 10; clickBtn.Parent = row
		clickBtn.Activated:Connect(function() expandedChatIds[item.id] = (not isExp) or nil; refreshChatView() end)
		totalH += rowH + 2
	end
	R.dmEmptyLbl.Visible = (#filtered == 0)
	R.dmScroll.CanvasSize = (#filtered == 0) and UDim2.fromOffset(0, 36) or UDim2.fromOffset(availW, totalH)
end

local function closeInspectCard()
	activeInspectUid = nil; combatSearchQuery = ""; R.combatSearchBox.Text = ""
	R.inspectCard.Visible = false; R.inspectSelBadge.Visible = false
	R.searchRow.Parent.Visible = true; R.countBar.Visible = true; R.listScroll.Visible = true
end

local function refreshInspectCard()
	if not activeInspectUid or not R.inspectCard.Visible then return end
	local rec = playerRecords[activeInspectUid]
	if not rec then return end
	for key, btn in pairs({ ALL = R.filterAllBtn, KILLS = R.filterKillsBtn, DEATHS = R.filterDeathsBtn }) do
		local active = (logFilter == key)
		btn.BackgroundColor3 = active and C.ORANGE or C.BLACK; btn.TextColor3 = active and C.BLACK or C.GRAY
	end
	local livePlr = Players:GetPlayerByUserId(rec.userId)
	if livePlr then syncLeaderboardKillsForPlayer(livePlr) end
	R.inspectDot.BackgroundColor3 = rec.online and C.ONLINE or (rec.preAdded and C.ORANGE or C.GRAY)
	R.inspectNameLbl.Text = rec.displayName; R.inspectSelBadge.Visible = (selectedUids[rec.userId] == true)
	R.inspectSubLbl.Text = rec.preAdded and string.format("PRE-ADDED  ·  #%d", rec.userId) or string.format("@%s  ·  #%d", rec.name, rec.userId)
	if rec.preAdded then
		R.inspectTimeLbl.Text = "WAITING FOR JOIN (SEL)"; R.kpiTotalVal.Text = "N/A"; R.kpiSessionVal.Text = "N/A"; R.kpiDeathsVal.Text = "N/A"
	else
		R.inspectTimeLbl.Text = string.format("IN %s  |  OUT %s  |  %s", formatClock(rec.joinedAtWall), rec.online and "-" or formatClock(rec.leftAtWall), formatDuration(getPlaySeconds(rec)))
		R.kpiTotalVal.Text = (rec.lastKills ~= nil) and tostring(rec.lastKills) or "N/A"
		R.kpiSessionVal.Text = tostring(rec.sessionKills or 0); R.kpiDeathsVal.Text = tostring(rec.deaths or 0)
	end
	for _, child in ipairs(R.combatRowsHolder:GetChildren()) do if child:IsA("Frame") then child:Destroy() end end
	local cq = string.lower(string.match(combatSearchQuery or "", "^%s*(.-)%s*$") or "")
	local shown = 0
	for idx, row in ipairs(rec.combatRows) do
		local typeMatch = (logFilter == "ALL") or (logFilter == "KILLS" and row.kind == "KILL") or (logFilter == "DEATHS" and row.kind == "DEATH")
		local nameMatch = (cq == "") or string.find(string.lower(row.counterpart), cq, 1, true) or string.find(string.lower(row.detail), cq, 1, true)
		if typeMatch and nameMatch then
			shown += 1
			local lineFrame = Instance.new("Frame")
			lineFrame.LayoutOrder = idx; lineFrame.Size = UDim2.new(1, 0, 0, 20)
			lineFrame.BackgroundColor3 = (shown % 2 == 1) and C.BLACK or C.PANEL; lineFrame.BorderSizePixel = 0; lineFrame.ZIndex = 14; lineFrame.Parent = R.combatRowsHolder
			Instance.new("UICorner", lineFrame).CornerRadius = UDim.new(0, 4)
			local tLbl = UI.StyleText(Instance.new("TextLabel"), C.GRAY)
			tLbl.Position = UDim2.new(0, 4, 0, 0); tLbl.Size = UDim2.new(0.21, -4, 1, 0); tLbl.BackgroundTransparency = 1; tLbl.Text = row.time; tLbl.TextSize = 8; tLbl.Font = Enum.Font.GothamMedium; tLbl.TextXAlignment = Enum.TextXAlignment.Left; tLbl.ZIndex = 15; tLbl.Parent = lineFrame
			local isKill = (row.kind == "KILL")
			local kLbl = UI.StyleText(Instance.new("TextLabel"), isKill and C.ONLINE or C.DANGER)
			kLbl.Position = UDim2.new(0.21, 0, 0, 0); kLbl.Size = UDim2.new(0.14, -2, 1, 0); kLbl.BackgroundTransparency = 1; kLbl.Text = isKill and "KILL" or "DIED"; kLbl.TextSize = 8; kLbl.Font = Enum.Font.GothamBold; kLbl.TextXAlignment = Enum.TextXAlignment.Left; kLbl.ZIndex = 15; kLbl.Parent = lineFrame
			local pLbl = UI.StyleText(Instance.new("TextLabel"), C.WHITE)
			pLbl.Position = UDim2.new(0.35, 0, 0, 0); pLbl.Size = UDim2.new(0.65, -6, 1, 0); pLbl.BackgroundTransparency = 1; pLbl.Text = row.counterpart; pLbl.TextSize = 8; pLbl.Font = Enum.Font.GothamMedium; pLbl.TextTruncate = Enum.TextTruncate.AtEnd; pLbl.TextXAlignment = Enum.TextXAlignment.Left; pLbl.ZIndex = 15; pLbl.Parent = lineFrame
		end
	end
	if shown == 0 then
		local emptyFrame = Instance.new("Frame"); emptyFrame.Size = UDim2.new(1, 0, 0, 22); emptyFrame.BackgroundTransparency = 1; emptyFrame.ZIndex = 14; emptyFrame.Parent = R.combatRowsHolder
		local eLbl = UI.StyleText(Instance.new("TextLabel"), C.GRAY); eLbl.Size = UDim2.fromScale(1, 1); eLbl.BackgroundTransparency = 1; eLbl.Text = "NO RECORDS"; eLbl.TextSize = 9; eLbl.Font = Enum.Font.GothamBold; eLbl.ZIndex = 15; eLbl.Parent = emptyFrame
		shown = 1
	end
	local rowsH = shown * 22
	R.combatRowsHolder.Size = UDim2.new(1, -20, 0, rowsH)
	R.inspectCard.CanvasSize = UDim2.fromOffset(0, 184 + rowsH)
end

local function rebuildPlayerList()
	for _, child in ipairs(R.listScroll:GetChildren()) do if child:IsA("Frame") then child:Destroy() end end
	for _, plr in ipairs(Players:GetPlayers()) do syncLeaderboardKillsForPlayer(plr) end
	refreshCountBar()
	local w = math.max(240, R.listScroll.AbsoluteSize.X - 18)
	R.listGrid.CellSize = UDim2.fromOffset(math.floor((w - 6) * 0.5), 56)
	local q = string.lower(string.match(searchQuery or "", "^%s*(.-)%s*$") or "")
	local list = {}
	for _, rec in pairs(playerRecords) do
		if q == "" or string.find(string.lower(rec.displayName), q, 1, true) or string.find(string.lower(rec.name), q, 1, true) or string.find(tostring(rec.userId), q, 1, true) then
			table.insert(list, rec)
		end
	end
	table.sort(list, function(a, b)
		if (a.online == true) ~= (b.online == true) then return a.online == true end
		if (selectedUids[a.userId] == true) ~= (selectedUids[b.userId] == true) then return selectedUids[a.userId] == true end
		local aK, bK = a.lastKills or -1, b.lastKills or -1
		if aK ~= bK then return aK > bK end
		if (a.joinOrder or 0) ~= (b.joinOrder or 0) then return (a.joinOrder or 0) > (b.joinOrder or 0) end
		return string.lower(a.name) < string.lower(b.name)
	end)
	for i, rec in ipairs(list) do
		local isSel = selectedUids[rec.userId] == true
		local card = Instance.new("Frame"); card.LayoutOrder = i; card.BackgroundColor3 = isSel and C.PANEL or C.BLACK; card.BorderSizePixel = 0; card.ZIndex = 7; card.Parent = R.listScroll
		Instance.new("UICorner", card).CornerRadius = UDim.new(0, 8)
		UI.AddBorder(card, isSel and C.ORANGE or (rec.online and C.BORDER or Color3.fromRGB(52, 52, 58)), isSel and 0.1 or 0.45)
		local selectBtn = Instance.new("TextButton"); selectBtn.Size = UDim2.new(1, -48, 1, 0); selectBtn.BackgroundTransparency = 1; selectBtn.Text = ""; selectBtn.ZIndex = 8; selectBtn.Parent = card
		local av = Instance.new("ImageLabel"); av.Size = UDim2.fromOffset(42, 42); av.Position = UDim2.fromOffset(6, 7); av.BackgroundColor3 = C.BLACK; av.BorderSizePixel = 0; av.Image = thumbCache[rec.userId] or "rbxassetid://0"; av.ImageTransparency = rec.online and 0 or 0.45; av.ZIndex = 9; av.Parent = selectBtn
		Instance.new("UICorner", av).CornerRadius = UDim.new(0, 6)
		if not thumbCache[rec.userId] and not thumbFetching[rec.userId] then
			thumbFetching[rec.userId] = true
			task.spawn(function()
				local content, isReady = "", false
				pcall(function() content, isReady = Players:GetUserThumbnailAsync(rec.userId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size150x150) end)
				thumbFetching[rec.userId] = nil
				if content and content ~= "" and isReady then thumbCache[rec.userId] = content; if av and av.Parent then av.Image = content end end
			end)
		end
		local dot = Instance.new("Frame"); dot.AnchorPoint = Vector2.new(1, 0.5); dot.Position = UDim2.new(1, -4, 0, 16); dot.Size = UDim2.fromOffset(7, 7); dot.BackgroundColor3 = rec.online and C.ONLINE or (rec.preAdded and C.ORANGE or C.GRAY); dot.BorderSizePixel = 0; dot.ZIndex = 10; dot.Parent = selectBtn
		Instance.new("UICorner", dot).CornerRadius = UDim.new(1, 0)
		local nameLbl = UI.StyleText(Instance.new("TextLabel"), isSel and C.ORANGE or (rec.online and C.WHITE or C.GRAY)); nameLbl.Position = UDim2.fromOffset(54, 7); nameLbl.Size = UDim2.new(1, -70, 0, 18); nameLbl.BackgroundTransparency = 1; nameLbl.Text = rec.displayName; nameLbl.TextSize = 11; nameLbl.Font = Enum.Font.GothamBold; nameLbl.TextTruncate = Enum.TextTruncate.AtEnd; nameLbl.TextXAlignment = Enum.TextXAlignment.Left; nameLbl.ZIndex = 9; nameLbl.Parent = selectBtn
		local idLbl = UI.StyleText(Instance.new("TextLabel"), C.GRAY); idLbl.Position = UDim2.fromOffset(54, 28); idLbl.Size = UDim2.new(1, -60, 0, 16); idLbl.BackgroundTransparency = 1
		idLbl.Text = rec.preAdded and ("PRE @" .. tostring(rec.userId)) or ((rec.lastKills ~= nil) and string.format("@%s · %dK", rec.name, rec.lastKills) or ("@" .. rec.name))
		idLbl.TextSize = 9; idLbl.Font = Enum.Font.Gotham; idLbl.TextTruncate = Enum.TextTruncate.AtEnd; idLbl.TextXAlignment = Enum.TextXAlignment.Left; idLbl.ZIndex = 9; idLbl.Parent = selectBtn
		local detailBtn = UI.StyleText(Instance.new("TextButton"), isSel and C.BLACK or C.WHITE); detailBtn.AnchorPoint = Vector2.new(1, 0.5); detailBtn.Position = UDim2.new(1, -5, 0.5, 0); detailBtn.Size = UDim2.fromOffset(40, 26); detailBtn.BackgroundColor3 = isSel and C.ORANGE or C.BLACK; detailBtn.Text = "Detail"; detailBtn.TextSize = 8; detailBtn.Font = Enum.Font.GothamBold; detailBtn.ZIndex = 10; detailBtn.Parent = card
		Instance.new("UICorner", detailBtn).CornerRadius = UDim.new(0, 6); UI.AddBorder(detailBtn, isSel and C.ORANGE or C.BORDER, 0.35)
		selectBtn.Activated:Connect(function() selectedUids[rec.userId] = (not isSel) or nil; rebuildPlayerList() end)
		detailBtn.Activated:Connect(function()
			activeInspectUid = rec.userId; logFilter = "ALL"; combatSearchQuery = ""; R.combatSearchBox.Text = ""
			R.searchRow.Parent.Visible = false; R.countBar.Visible = false; R.listScroll.Visible = false
			R.inspectCard.Visible = true; R.inspectCard.CanvasPosition = Vector2.zero
			R.inspectThumb.Image = thumbCache[rec.userId] or "rbxassetid://0"; refreshInspectCard()
		end)
	end
	R.listScroll.CanvasSize = UDim2.fromOffset(0, math.ceil(#list * 0.5) * 62 + 14)
end

local function switchMainTab(tab)
	activeMainTab = tab
	local isHub = (tab == "HUB")
	R.hubFrame.Visible = isHub; R.subHeader.Visible = not isHub
	R.playerPanel.Visible = (tab == "PLAYER"); R.setPanel.Visible = (tab == "SET"); R.chatPanel.Visible = (tab == "CHAT")
	if isHub then closeInspectCard(); R.subTitleLbl.Text = ""; UI.SyncHubSizes()
	elseif tab == "PLAYER" then R.subTitleLbl.Text = "PLAYER"; closeInspectCard(); rebuildPlayerList()
	elseif tab == "SET" then R.subTitleLbl.Text = "SET"
	elseif tab == "CHAT" then
		R.subTitleLbl.Text = "CHAT"; hasUnreadDm = false; R.dmPopup.Visible = false
		chatPlayerPickerOpen = false; R.chatPlayerPicker.Visible = false
		R.dmScroll.Position = UDim2.fromOffset(0, 52); R.dmScroll.Size = UDim2.new(1, 0, 1, -52)
		syncHubBadges(); syncGameChatFeed(); refreshChatView()
	end
end

local function setMenuExpanded(open)
	expanded = open
	R.expandBtn.Text = expanded and "-" or "+"
	R.expandBtn.BackgroundColor3 = expanded and C.BTN_HI or C.WHITE
	R.expandBtn.TextColor3 = expanded and C.WHITE or C.BLACK
	tweenToken += 1; local myToken = tweenToken
	if activeTween then activeTween:Cancel(); activeTween = nil end
	local w, targetH = L.getDockWidth(), L.getMenuHeight()
	R.dock.Size = UDim2.fromOffset(w, L.BAR_H)
	R.menuWindow.Position = UDim2.new(0.5, 0, 0, L.BAR_H + L.MENU_GAP)
	R.menuGui.Enabled = true
	if expanded then
		R.menuWindow.Visible = true; switchMainTab("HUB")
		activeTween = TweenService:Create(R.menuWindow, TweenInfo.new(0.22, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), { Size = UDim2.fromOffset(w, targetH) })
		activeTween:Play()
	else
		activeTween = TweenService:Create(R.menuWindow, TweenInfo.new(0.18, Enum.EasingStyle.Quint, Enum.EasingDirection.In), { Size = UDim2.fromOffset(w, 0) })
		activeTween.Completed:Connect(function(state)
			if myToken == tweenToken and state == Enum.PlaybackState.Completed and not expanded then R.menuWindow.Visible = false end
		end)
		activeTween:Play()
	end
end

local function syncAutoPickupBtn()
	if autoPickupEnabled then R.autoPickupBtn.BackgroundColor3 = C.ORANGE; R.autoPickupBtn.TextColor3 = C.BLACK; R.autoPickupBtn.Text = "AUTO: ON"
	else R.autoPickupBtn.BackgroundColor3 = C.BLACK; R.autoPickupBtn.TextColor3 = C.GRAY; R.autoPickupBtn.Text = "AUTO: OFF" end
end

local function getPingMs()
	local ping = 0
	pcall(function() local item = Stats.Network.ServerStatsItem["Data Ping"]; if item and item.GetValue then ping = math.floor(tonumber(item:GetValue()) or 0) end end)
	if ping <= 0 then pcall(function() ping = math.floor((player:GetNetworkPing() or 0) * 1000) end) end
	return math.max(0, ping)
end

local function refreshMetrics()
	if isDestroyed or not R.dock.Parent then return end
	local ok, list = pcall(function() return Players:GetPlayers() end)
	local ping = getPingMs()
	R.pingLbl.TextColor3 = (ping >= 200 and C.RED_PING) or (ping >= 90 and C.ORANGE) or (ping >= 75 and C.YELLOW) or C.WHITE
	R.pingLbl.Text = string.format("%dms", ping)
	R.countMetricLbl.TextColor3 = C.WHITE
	R.countMetricLbl.Text = tostring((ok and type(list) == "table") and #list or 0)
end

-- 이벤트 바인딩
trackConn(R.expandBtn.Activated:Connect(function() setMenuExpanded(not expanded) end))
trackConn(R.centerBtn.Activated:Connect(function() if activeAlert then activeAlert = nil; table.clear(alertQueue); refreshCenterAlert() end end))
trackConn(R.hubPlayerBtn.Activated:Connect(function() switchMainTab("PLAYER") end))
trackConn(R.hubSetBtn.Activated:Connect(function() switchMainTab("SET") end))
trackConn(R.hubChatBtn.Activated:Connect(function() switchMainTab("CHAT") end))
trackConn(R.backToHubBtn.Activated:Connect(function() switchMainTab("HUB") end))
trackConn(R.inspectCloseBtn.Activated:Connect(closeInspectCard))

for key, btn in pairs({ ALL = R.filterAllBtn, KILLS = R.filterKillsBtn, DEATHS = R.filterDeathsBtn }) do
	trackConn(btn.Activated:Connect(function() logFilter = key; refreshInspectCard() end))
end
trackConn(R.combatSearchBox:GetPropertyChangedSignal("Text"):Connect(function() combatSearchQuery = R.combatSearchBox.Text or ""; refreshInspectCard() end))
trackConn(R.searchBox:GetPropertyChangedSignal("Text"):Connect(function() searchQuery = R.searchBox.Text or ""; if expanded and activeMainTab == "PLAYER" then rebuildPlayerList() end end))
trackConn(R.chatSearchBox:GetPropertyChangedSignal("Text"):Connect(function() chatSearchQuery = R.chatSearchBox.Text or ""; if expanded and activeMainTab == "CHAT" then refreshChatView() end end))

trackConn(R.chatAllBtn.Activated:Connect(function() chatFilters.CHAT = false; chatFilters.DM = false; table.clear(chatPlayerFilterUids); refreshChatView() end))
trackConn(R.chatMsgBtn.Activated:Connect(function() chatFilters.CHAT = not chatFilters.CHAT; refreshChatView() end))
trackConn(R.chatDmBtn.Activated:Connect(function() chatFilters.DM = not chatFilters.DM; refreshChatView() end))
trackConn(R.chatPlayerFilterBtn.Activated:Connect(function()
	chatPlayerPickerOpen = not chatPlayerPickerOpen; R.chatPlayerPicker.Visible = chatPlayerPickerOpen
	if chatPlayerPickerOpen then rebuildChatPlayerPicker(); R.dmScroll.Position = UDim2.fromOffset(0, 162); R.dmScroll.Size = UDim2.new(1, 0, 1, -162)
	else R.dmScroll.Position = UDim2.fromOffset(0, 52); R.dmScroll.Size = UDim2.new(1, 0, 1, -52) end
end))

trackConn(R.preAddBtn.Activated:Connect(function()
	if isResolvingPreAdd then return end
	local raw = R.searchBox.Text; isResolvingPreAdd = true; R.preAddBtn.Text = "..."
	task.spawn(function()
		local uid, resolvedName, errReason = resolveTargetToUserId(raw)
		isResolvingPreAdd = false
		if not uid then
			R.preAddBtn.BackgroundColor3 = C.DANGER; R.preAddBtn.TextColor3 = C.WHITE; R.preAddBtn.Text = errReason or "ERR"
			R.searchBoxStroke.Color = C.RED_PING; R.searchBoxStroke.Transparency = 0.05
			task.delay(1.4, function()
				if not isDestroyed then R.preAddBtn.BackgroundColor3 = C.PANEL; R.preAddBtn.TextColor3 = C.ORANGE; R.preAddBtn.Text = "+ @ID"; R.searchBoxStroke.Color = C.BORDER; R.searchBoxStroke.Transparency = 0.25 end
			end)
			return
		end
		preAddPlayerByUserId(uid, resolvedName); R.searchBox.Text = ""; searchQuery = ""
		flashButton(R.preAddBtn, C.PANEL, C.ORANGE, 0.35); rebuildPlayerList()
	end)
end))

trackConn(R.autoPickupBtn.Activated:Connect(function()
	autoPickupEnabled = not autoPickupEnabled; syncAutoPickupBtn()
	R.statusLbl.TextColor3 = autoPickupEnabled and C.ONLINE or C.GRAY
	R.statusLbl.Text = autoPickupEnabled and "AUTO PICKUP: ON" or "AUTO PICKUP: OFF"
end))

trackConn(R.delSelectedBtn.Activated:Connect(function()
	flashButton(R.delSelectedBtn, C.DARK_GRAY, C.WHITE, 0.35)
	local tool = (player.Character and player.Character:FindFirstChildOfClass("Tool")) or (player:FindFirstChildOfClass("Backpack") and player:FindFirstChildOfClass("Backpack"):FindFirstChildOfClass("Tool"))
	if tool then
		local n = tool.Name; pcall(function() tool:Destroy() end)
		R.statusLbl.TextColor3 = C.ORANGE; R.statusLbl.Text = "DELETED: " .. trimFront(n, 24)
	else
		R.statusLbl.TextColor3 = C.GRAY; R.statusLbl.Text = "NO SELECTED TOOL"
	end
end))

trackConn(R.copyLoaderBtn.Activated:Connect(function()
	flashButton(R.copyLoaderBtn, C.PANEL, C.WHITE, 0.35)
	if copyText(LOADER_SCRIPT) then R.statusLbl.TextColor3 = C.ORANGE; R.statusLbl.Text = "COPIED LOADER"
	else print(LOADER_SCRIPT); R.statusLbl.TextColor3 = C.GRAY; R.statusLbl.Text = "PRINTED TO CONSOLE" end
end))

trackConn(R.rejoinBtn.Activated:Connect(function()
	R.statusLbl.TextColor3 = C.ORANGE; R.statusLbl.Text = "REJOINING SAME SERVER..."
	local ok = pcall(function()
		if game.JobId and game.JobId ~= "" then TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, player)
		else TeleportService:Teleport(game.PlaceId, player) end
	end)
	if not ok then R.statusLbl.TextColor3 = C.GRAY; R.statusLbl.Text = "REJOIN FAILED" end
end))

trackConn(Players.PlayerAdded:Connect(function(plr)
	recordPlayer(plr, true, false); bindCharacterDeathTracker(plr); refreshCountBar()
	if expanded and activeMainTab == "PLAYER" then task.defer(rebuildPlayerList) end
	if activeInspectUid == plr.UserId then refreshInspectCard() end
end))

trackConn(Players.PlayerRemoving:Connect(function(plr)
	recordPlayer(plr, false, false); lastAttackerByVictim[plr.UserId] = nil; lastKillCreditAt[plr.UserId] = nil
	if charDeathConns[plr.UserId] then pcall(function() charDeathConns[plr.UserId]:Disconnect() end); charDeathConns[plr.UserId] = nil end
	refreshCountBar()
	if expanded and activeMainTab == "PLAYER" then task.defer(rebuildPlayerList) end
	if activeInspectUid == plr.UserId then refreshInspectCard() end
end))

local function isPrivateChannel(msg)
	local name = string.lower(tostring(msg and msg.TextChannel and msg.TextChannel.Name or ""))
	return string.find(name, "whisper", 1, true) or string.find(name, "dm", 1, true) or string.find(name, "private", 1, true) or string.find(name, "rbxwhisper", 1, true)
end

local function hookTextChatMessage(msg)
	local src = msg and msg.TextSource
	local uid = src and tonumber(src.UserId) or 0
	if not uid or uid <= 0 then return end
	local plr = Players:GetPlayerByUserId(uid)
	local sender = (plr and plr.DisplayName) or src.Name
	if not sender or sender == "" then return end
	pushPlayerMessage(msg.Text or "", uid, sender, (uid ~= player.UserId and isPrivateChannel(msg)) and "DM" or "CHAT")
end

local hookedChannels = {}
local function bindTextChannel(ch)
	if not ch or not ch:IsA("TextChannel") or hookedChannels[ch] then return end
	hookedChannels[ch] = true
	pcall(function() if ch.MessageReceived then trackConn(ch.MessageReceived:Connect(hookTextChatMessage)) end end)
end

pcall(function()
	if TextChatService.MessageReceived then trackConn(TextChatService.MessageReceived:Connect(hookTextChatMessage)) end
	if TextChatService.SendingMessage then
		trackConn(TextChatService.SendingMessage:Connect(function(msg)
			if msg then pushPlayerMessage(msg.Text or "", player.UserId, player.DisplayName, isPrivateChannel(msg) and "DM" or "CHAT") end
		end))
	end
	local channels = TextChatService:FindFirstChild("TextChannels")
	if channels then
		for _, ch in ipairs(channels:GetDescendants()) do bindTextChannel(ch) end
		trackConn(channels.DescendantAdded:Connect(bindTextChannel))
	end
end)

pcall(function()
	local ev = ReplicatedStorage:FindFirstChild("DefaultChatSystemChatEvents")
	local onMsg = ev and ev:FindFirstChild("OnMessageDoneFiltering")
	if onMsg and onMsg:IsA("RemoteEvent") then
		trackConn(onMsg.OnClientEvent:Connect(function(data)
			if type(data) ~= "table" then return end
			local uid = tonumber(data.SpeakerUserId) or 0
			if uid <= 0 then return end
			local plr = Players:GetPlayerByUserId(uid)
			local sender = (plr and plr.DisplayName) or tostring(data.FromSpeaker or "")
			if sender == "" then return end
			local ch = string.lower(tostring(data.ChannelName or data.OriginalChannel or ""))
			pushPlayerMessage(tostring(data.Message or ""), uid, sender, (uid ~= player.UserId and (string.find(ch, "whisper", 1, true) or string.find(ch, "dm", 1, true))) and "DM" or "CHAT")
		end))
	end
end)

local function getPromptPosition(prompt)
	local p = prompt.Parent
	if not p then return nil end
	if p:IsA("BasePart") then return p.Position end
	if p:IsA("Attachment") then return p.WorldPosition end
	if p:IsA("Model") and p.PrimaryPart then return p.PrimaryPart.Position end
	return nil
end

local acc, scanAcc, inspectAcc, chatSyncAcc = 0, 0, 0, 0
trackConn(RunService.RenderStepped:Connect(function(dt)
	if isDestroyed then return end
	if activeAlert and os.clock() >= activeAlert.expiresAt then
		if #alertQueue > 0 then local nextItem = table.remove(alertQueue, 1); nextItem.expiresAt = os.clock() + ALERT_DURATION; activeAlert = nextItem
		else activeAlert = nil end
		refreshCenterAlert()
	end
	acc += dt; if acc >= 0.4 then acc = 0; refreshMetrics() end
	inspectAcc += dt
	if inspectAcc >= 1.0 then
		inspectAcc = 0
		for _, plr in ipairs(Players:GetPlayers()) do syncLeaderboardKillsForPlayer(plr) end
		if expanded and activeMainTab == "PLAYER" and activeInspectUid then refreshInspectCard() end
	end
	chatSyncAcc += dt; if chatSyncAcc >= 1.5 then chatSyncAcc = 0; syncGameChatFeed() end
	scanAcc += dt
	if scanAcc >= 0.35 and autoPickupEnabled then
		scanAcc = 0
		local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		if root then
			for _, desc in ipairs(Workspace:GetDescendants()) do
				if desc:IsA("ProximityPrompt") and desc.Enabled then
					local pos = getPromptPosition(desc)
					if pos and (pos - root.Position).Magnitude <= AUTO_PICKUP_RADIUS then
						local now = os.clock()
						if (promptDebounce[desc] or 0) <= now then
							promptDebounce[desc] = now + 1.5
							pcall(function() desc:InputHoldBegin(); task.delay(0.15, function() pcall(function() desc:InputHoldEnd() end) end) end)
						end
					end
				end
			end
		end
	end
end))

G.ValentineLogic = {
	Version = "1.0-Logic",
	Destroy = function()
		isDestroyed = true
		for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
		table.clear(conns)
		for _, c in pairs(charDeathConns) do pcall(function() c:Disconnect() end) end
		table.clear(charDeathConns)
		G.ValentineLogic = nil
	end,
}

syncGameChatFeed(); syncHubBadges(); syncAutoPickupBtn(); refreshCountBar(); refreshMetrics(); refreshCenterAlert()
