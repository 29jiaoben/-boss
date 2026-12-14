local genv = (getgenv and getgenv()) or _G
if genv.__XmasBossHub then pcall(genv.__XmasBossHub) end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local LP = Players.LocalPlayer

local ok, WindUI = pcall(function()
	return loadstring(game:HttpGet("https://raw.githubusercontent.com/Footagesus/WindUI/main/dist/main.lua"))()
end)
if not ok or not WindUI then warn("[圣诞Boss] WindUI 加载失败：", WindUI) return end

local BOSSES = {
	{ key = "Cookie Crusher",       cn = "饼干粉碎者" },
	{ key = "Frostfang Yeti",       cn = "霜牙雪怪" },
	{ key = "Peppermint Commander", cn = "薄荷指挥官" },
	{ key = "Krampus Warlord",      cn = "坎普斯军阀" },
	{ key = "North Star Titan",     cn = "北极星泰坦" },
}

local SETTINGS_FILE = "XmasBoss_interval.json"
local Intervals = {}
pcall(function()
	if isfile and readfile and isfile(SETTINGS_FILE) then
		local d = HttpService:JSONDecode(readfile(SETTINGS_FILE))
		if type(d) == "table" then Intervals = d end
	end
end)
local function saveIntervals()
	pcall(function() if writefile then writefile(SETTINGS_FILE, HttpService:JSONEncode(Intervals)) end end)
end
local DEFAULT_INTERVAL = 300

local running, autoFarm = true, false
local heightOffset = 0
local selected = {}
local st = {}
for _, b in ipairs(BOSSES) do
	selected[b.key] = false
	st[b.key] = { alive = false, deathAt = nil, timerLabel = nil, lastScan = 0, skipUntil = 0, lastHp = nil, lastChange = 0, guiCache = nil, guiAt = 0 }
end

local SUFFIX = { k = 1e3, m = 1e6, b = 1e9, t = 1e12 }
local function parseNum(s)
	if type(s) ~= "string" then return nil end
	local num, suf = s:gsub(",", ""):match("([%d%.]+)%s*([KkMmBbTt]?)")
	local n = tonumber(num)
	if not n then return nil end
	if suf and suf ~= "" then n = n * (SUFFIX[suf:lower()] or 1) end
	return n
end
local function fmtInt(n) return string.format("%d", math.floor((n or 0) + 0.5)) end
local function fmtTime(sec)
	sec = math.max(0, math.floor(sec))
	local h, m, s = math.floor(sec / 3600), math.floor(sec % 3600 / 60), sec % 60
	if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
	return string.format("%02d:%02d", m, s)
end
local function looksLikeTimer(t) return type(t) == "string" and t:find("%d+:%d%d") ~= nil end

local function getRoot(m)
	if m:IsA("BasePart") then return m end
	if m:IsA("Model") then
		return m.PrimaryPart or m:FindFirstChild("HumanoidRootPart") or m:FindFirstChildWhichIsA("BasePart", true)
	end
	return m:FindFirstChildWhichIsA("BasePart", true)
end

local function getBox(m, root)
	if m:IsA("Model") then
		local ok2, cf, size = pcall(function() return m:GetBoundingBox() end)
		if ok2 then return cf, size end
	end
	return root.CFrame, root.Size
end

local function guiHealthFor(m, s)
	if tick() - s.guiAt > 3 then
		s.guiAt = tick()
		local list = {}
		for _, d in ipairs(m:GetDescendants()) do
			if d:IsA("TextLabel") then list[#list + 1] = d end
		end
		local pg = LP:FindFirstChild("PlayerGui")
		if pg then
			for _, g in ipairs(pg:GetDescendants()) do
				if g:IsA("BillboardGui") and g.Adornee and g.Adornee:IsDescendantOf(m) then
					for _, d in ipairs(g:GetDescendants()) do
						if d:IsA("TextLabel") then list[#list + 1] = d end
					end
				end
			end
		end
		s.guiCache = list
	end
	for _, lbl in ipairs(s.guiCache or {}) do
		if lbl.Parent and lbl.Text ~= "" then
			local a, b = lbl.Text:match("([%d%.,]+%s*[KkMmBbTt]?)%s*/%s*([%d%.,]+%s*[KkMmBbTt]?)")
			if a and b then return parseNum(a), parseNum(b) end
		end
	end
end

local function readHealth(m, root, s)
	local bestHum = s.hum
	if not (bestHum and bestHum.Parent and bestHum:IsDescendantOf(m)) then
		bestHum = nil
		for _, d in ipairs(m:GetDescendants()) do
			if d:IsA("Humanoid") and (not bestHum or d.MaxHealth > bestHum.MaxHealth) then bestHum = d end
		end
		s.hum = bestHum
	end
	if bestHum then
		local hp = bestHum.Health
		if bestHum:GetState() == Enum.HumanoidStateType.Dead then hp = 0 end
		return hp, bestHum.MaxHealth, "Humanoid"
	end
	local hp, mx, src
	local function scanAttrs(inst, label)
		for name, v in pairs(inst:GetAttributes()) do
			if type(v) == "number" then
				local n = tostring(name):lower()
				if n:find("max") then mx = mx or v
				elseif n:find("health") or n == "hp" then hp = hp or v; src = src or label end
			end
		end
	end
	scanAttrs(m, "Attribute")
	if root and root ~= m then scanAttrs(root, "Attribute(Root)") end
	for _, d in ipairs(m:GetDescendants()) do
		if d:IsA("ValueBase") and typeof(d.Value) == "number" then
			local n = d.Name:lower()
			if n:find("max") then mx = mx or d.Value
			elseif n:find("health") or n == "hp" then hp = hp or d.Value; src = src or "Value:" .. d.Name end
		end
	end
	if hp then return hp, mx, src end
	local a, b = guiHealthFor(m, s)
	if a then return a, b, "GUI" end
	return nil, nil, nil
end

local function getBossInfo(b)
	local m = workspace:FindFirstChild(b.key)
	if not m or not m.Parent then return nil end
	local root = getRoot(m)
	local hp, mx, src = readHealth(m, root, st[b.key])
	local hum = st[b.key].hum
	if hum and hum.Parent and hum.RootPart then root = hum.RootPart end
	local alive = root ~= nil and not (hp ~= nil and hp <= 0)
	return { model = m, root = root, hp = hp, maxHp = mx, src = src, alive = alive }
end

local function scanGuiTimer(b)
	local pg = LP:FindFirstChild("PlayerGui")
	if not pg then return nil end
	local en = b.key:lower()
	for _, d in ipairs(pg:GetDescendants()) do
		if d:IsA("TextLabel") and looksLikeTimer(d.Text) then
			local sg = d:FindFirstAncestorWhichIsA("ScreenGui")
			local sgn = sg and sg.Name:lower() or ""
			if not (sgn:find("wind") or sgn:find("xmas")) then
				local p = d:GetFullName():lower()
				if p:find(en, 1, true) or d.Text:lower():find(en, 1, true) or d.Text:find(b.cn, 1, true) then
					return d
				end
			end
		end
	end
end

local function refreshText(b, info)
	local s = st[b.key]
	if info and info.alive then return "已刷新" end
	if not (s.timerLabel and s.timerLabel.Parent and looksLikeTimer(s.timerLabel.Text)) then
		s.timerLabel = nil
		if tick() - s.lastScan > 4 then s.lastScan = tick(); s.timerLabel = scanGuiTimer(b) end
	end
	if s.timerLabel then return (s.timerLabel.Text:gsub("%s+", " ")) end
	if info then
		for name, v in pairs(info.model:GetAttributes()) do
			local n = tostring(name):lower()
			if n:find("spawn") and type(v) == "number" then
				return fmtTime(v > 1e9 and v - os.time() or v)
			end
		end
	end
	if s.deathAt then
		local left = s.deathAt + (Intervals[b.key] or DEFAULT_INTERVAL) - os.time()
		local tag = Intervals[b.key] and "(实测估算)" or "(默认估算)"
		return (left > 0 and fmtTime(left) or "即将刷新") .. " " .. tag
	end
	return "未知(看到击杀后开始计时)"
end

local function trackAlive(b, info)
	local s = st[b.key]
	local nowAlive = info ~= nil and info.alive
	if s.alive and not nowAlive then
		s.deathAt = os.time()
	elseif not s.alive and nowAlive and s.deathAt then
		local dt = os.time() - s.deathAt
		if dt >= 5 then Intervals[b.key] = dt; saveIntervals() end
	end
	s.alive = nowAlive
end

local function getChar()
	local char = LP.Character
	if not char or not char.Parent then return end
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char:FindFirstChild("HumanoidRootPart")
	if not hum or not root or hum.Health <= 0 then return end
	return char, hum, root
end

local function equipPunch()
	local char = LP.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hum then return end
	local p = char:FindFirstChild("Punch")
	if p and p:IsA("Tool") then hum:EquipTool(p) return end
	local bp = LP:FindFirstChildOfClass("Backpack")
	p = bp and bp:FindFirstChild("Punch")
	if p and p:IsA("Tool") then hum:EquipTool(p) end
end

local function doPunch()
	pcall(function()
		local ev = LP:FindFirstChild("muscleEvent")
		if ev then ev:FireServer("punch", "leftHand"); ev:FireServer("punch", "rightHand") end
	end)
	pcall(function()
		local p = LP.Character and LP.Character:FindFirstChild("Punch")
		if p and p:IsA("Tool") then p:Activate() end
	end)
end

local function collectTargets(info)
	local list, seen = {}, {}
	local function add(p) if p and p:IsA("BasePart") and not seen[p] then seen[p] = true; list[#list + 1] = p end end
	local m = info.model
	add(m:FindFirstChild("BossDamageHitbox", true))
	add(m:FindFirstChild("Head", true))
	add(info.root)
	local parts = {}
	for _, d in ipairs(m:GetDescendants()) do
		if d:IsA("BasePart") then parts[#parts + 1] = d end
	end
	table.sort(parts, function(a, b2) return a.Size.Magnitude > b2.Size.Magnitude end)
	for i = 1, math.min(4, #parts) do add(parts[i]) end
	return list
end

local function touchBoss(info, key)
	if not firetouchinterest then return end
	local char = LP.Character
	if not char then return end
	local hands = {}
	for _, n in ipairs({ "LeftHand", "Left Hand", "Left Arm", "RightHand", "Right Hand", "Right Arm" }) do
		local h = char:FindFirstChild(n)
		if h then hands[#hands + 1] = h end
	end
	local s = st[key]
	if not s.targets or s.targetsModel ~= info.model or tick() - (s.targetsAt or 0) > 1.5 then
		s.targets = collectTargets(info); s.targetsModel = info.model; s.targetsAt = tick()
	end
	local targets = s.targets
	if #hands == 0 or #targets == 0 then return end
	for _, t in ipairs(targets) do for _, h in ipairs(hands) do pcall(firetouchinterest, t, h, 0) end end
	task.wait(0.01)
	for _, t in ipairs(targets) do for _, h in ipairs(hands) do pcall(firetouchinterest, t, h, 1) end end
end

local function aimInfo(info, key)
	local s = st[key]
	if s.aim and s.aimModel == info.model and tick() - s.aimAt < 0.4 then return s.aim end
	local rp = info.root.Position
	local sum, sumV, parts = 0, Vector3.zero, {}
	for _, d in ipairs(info.model:GetDescendants()) do
		if d:IsA("BasePart") and d.Transparency < 0.95 then
			local v = d.Size.X * d.Size.Y * d.Size.Z
			sum += v; sumV += d.Position * v; parts[#parts + 1] = d
		end
	end
	local center, topY, usedCentroid = rp, rp.Y + info.root.Size.Y * 0.5, false
	if sum > 0 then
		local c = sumV / sum
		if (c - rp).Magnitude > 25 then
			center, topY, usedCentroid = c, c.Y, true
			for _, p in ipairs(parts) do
				if (p.Position - c).Magnitude < 80 then topY = math.max(topY, p.Position.Y + p.Size.Y * 0.5) end
			end
		end
	end
	s.aim = { center = center, topY = topY, usedCentroid = usedCentroid }
	s.aimModel, s.aimAt = info.model, tick()
	return s.aim
end

local function topCFrame(info, key)
	local a = aimInfo(info, key)
	local pos = Vector3.new(a.center.X, a.topY + 6 + heightOffset, a.center.Z)
	return CFrame.lookAt(pos, a.center)
end

local lockTarget
local hbConn = RunService.Heartbeat:Connect(function()
	if not lockTarget then return end
	pcall(function()
		local _, _, root = getChar()
		if root then
			root.CFrame = lockTarget
			root.AssemblyLinearVelocity = Vector3.zero
			root.AssemblyAngularVelocity = Vector3.zero
		end
	end)
end)

local function releaseChar()
	lockTarget = nil
	pcall(function()
		local hum = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
		if hum then hum.PlatformStand = false; hum.AutoRotate = true end
	end)
end

local function pickTarget()
	local _, _, myRoot = getChar()
	local best, bestD, bestB
	for _, b in ipairs(BOSSES) do
		local s = st[b.key]
		if selected[b.key] and tick() >= s.skipUntil then
			local info = getBossInfo(b)
			if info and info.alive then
				local d = myRoot and (info.root.Position - myRoot.Position).Magnitude or 0
				if not bestD or d < bestD then best, bestD, bestB = info, d, b end
			end
		end
	end
	return best, bestB
end

local currentKey
local farmThread
local function startFarm()
	if autoFarm then return end
	autoFarm = true
	WindUI:Notify({ Title = "提示", Content = "自动击杀圣诞节Boss 已开启" })
	farmThread = task.spawn(function()
		while autoFarm and running do
			pcall(function()
				local _, hum, root = getChar()
				if not root then lockTarget = nil return end
				local info, b = pickTarget()
				if info then
					local s = st[b.key]
					if currentKey ~= b.key then currentKey = b.key; s.lastHp = info.hp; s.lastChange = tick() end
					if info.hp then
						if s.lastHp == nil or info.hp < s.lastHp - 0.001 then
							s.lastHp = info.hp; s.lastChange = tick()
						elseif tick() - s.lastChange > 8 then
							s.skipUntil = tick() + 10
							s.lastChange = tick()
							currentKey = nil
							WindUI:Notify({ Title = "提示", Content = b.cn .. " 打不动，暂时跳过 10 秒" })
							return
						end
					end
					hum.PlatformStand = true
					hum.AutoRotate = false
					lockTarget = topCFrame(info, b.key)
					root.CFrame = lockTarget
					equipPunch(); doPunch(); touchBoss(info, b.key)
				else
					currentKey = nil
					if lockTarget then releaseChar() end
				end
			end)
			task.wait(0.12)
		end
		releaseChar()
	end)
end

local function stopFarm()
	autoFarm = false
	if farmThread then pcall(task.cancel, farmThread); farmThread = nil end
	releaseChar()
end

local function dumpBoss(b)
	local out = {}
	local function w(s) out[#out + 1] = s end
	local m = workspace:FindFirstChild(b.key)
	w("===== " .. b.key .. " (" .. b.cn .. ") =====")
	if not m then w("不存在于 Workspace（未刷新/已移除）") return table.concat(out, "\n") end
	w("ClassName=" .. m.ClassName .. "  子节点数=" .. #m:GetChildren() .. "  后代数=" .. #m:GetDescendants())
	local root = getRoot(m)
	if root then
		w(string.format("Root=%s(%s) Pos=%s Size=%s Anchored=%s", root.Name, root.ClassName, tostring(root.Position), tostring(root.Size), tostring(root.Anchored)))
	end
	local info = getBossInfo(b)
	if info then w(string.format("读取血量: %s / %s  来源=%s  判定存活=%s", tostring(info.hp), tostring(info.maxHp), tostring(info.src), tostring(info.alive))) end
	if info and info.root then
		local a = aimInfo(info, b.key)
		w(string.format("瞄准点=%s 使用重心=%s (Root与重心距离=%.1f)", tostring(a.center), tostring(a.usedCentroid), (a.center - info.root.Position).Magnitude))
	end
	for k, v in pairs(m:GetAttributes()) do w("Attribute " .. tostring(k) .. " = " .. tostring(v)) end
	local n = 0
	for _, d in ipairs(m:GetDescendants()) do
		n += 1
		if n > 120 then w("...(已截断)") break end
		local line = d:GetFullName():gsub("^.-" .. b.key:gsub("%p", "%%%0"), b.key) .. " [" .. d.ClassName .. "]"
		if d:IsA("ValueBase") then line ..= " = " .. tostring(d.Value) end
		if d:IsA("Humanoid") then line ..= string.format(" HP=%s/%s State=%s", d.Health, d.MaxHealth, tostring(d:GetState())) end
		if d:IsA("TextLabel") then line ..= " Text=\"" .. d.Text .. "\"" end
		if not (d:IsA("BasePart") or d:IsA("Attachment") or d:IsA("Weld") or d:IsA("Motor6D") or d:IsA("SpecialMesh") or d:IsA("Decal")) or d:IsA("ValueBase") then
			w(line)
		end
		for k, v in pairs(d:GetAttributes()) do w("   attr " .. tostring(k) .. " = " .. tostring(v)) end
	end
	return table.concat(out, "\n")
end

local function dumpAll()
	local all = {}
	for _, b in ipairs(BOSSES) do all[#all + 1] = dumpBoss(b) end
	local text = table.concat(all, "\n\n")
	print(text)
	local copied = false
	if setclipboard then copied = pcall(setclipboard, text) end
	WindUI:Notify({ Title = "侦测完成", Content = copied and "结构已复制到剪贴板，也已输出到F9控制台" or "已输出到F9控制台（当前执行器不支持复制）" })
end

local Window = WindUI:CreateWindow({
	Title = "圣诞Boss · 力量传奇",
	Author = "Christmas Boss",
	Folder = "XmasBossHub",
	Icon = "gift",
	Theme = "Dark",
	Size = UDim2.fromOffset(520, 440),
	MinSize = Vector2.new(340, 300),
	MaxSize = Vector2.new(880, 640),
	SideBarWidth = 150,
	ToggleKey = Enum.KeyCode.RightControl,
	Resizable = true,
	Transparent = true,
	Acrylic = true,
	ScrollBarEnabled = true,
	OpenButton = { Title = "圣诞Boss", Icon = "gift", Enabled = true, Draggable = true, OnlyMobile = false, Scale = 0.86 },
})

local Tab = Window:Tab({ Title = "自动击杀圣诞节boss", Icon = "skull" })

local StatusSec = Tab:Section({ Title = "Boss状态", Icon = "activity", Box = true, BoxBorder = true, Opened = true })
local paras = {}
for _, b in ipairs(BOSSES) do
	paras[b.key] = StatusSec:Paragraph({ Title = b.cn, Desc = "读取中..." })
end

local FarmSec = Tab:Section({ Title = "自动击杀", Icon = "swords", Box = true, BoxBorder = true, Opened = true })
FarmSec:Toggle({
	Title = "自动击杀圣诞节boss", Type = "Toggle", Value = false,
	Callback = function(v)
		if v then startFarm() else stopFarm(); WindUI:Notify({ Title = "提示", Content = "自动击杀已关闭" }) end
	end,
})

FarmSec:Slider({
	Title = "击杀圣诞节boss高度", Desc = "站在Boss顶部上方的额外高度，默认0；打不到就调小/调大试试",
	Value = { Min = 0, Max = 100, Default = 0 }, Step = 1,
	Callback = function(v) heightOffset = v end,
})

local PickSec = Tab:Section({ Title = "勾选圣诞节boss", Icon = "list-checks", Box = true, BoxBorder = true, Opened = true })
for _, b in ipairs(BOSSES) do
	PickSec:Toggle({
		Title = b.cn, Desc = b.key, Type = "Toggle", Value = false,
		Callback = function(v) selected[b.key] = v end,
	})
end

local function setPara(p, title, desc)
	pcall(function() p:SetTitle(title) end)
	pcall(function() p:SetDesc(desc) end)
end

local lastMax = {}
task.spawn(function()
	task.wait(1)
	while running do
		for _, b in ipairs(BOSSES) do
			pcall(function()
				local info = getBossInfo(b)
				trackAlive(b, info)
				local hp, mx = 0, lastMax[b.key]
				if info and info.alive and info.hp then
					hp = info.hp
					if info.maxHp then mx = info.maxHp; lastMax[b.key] = mx end
				elseif info and info.maxHp then
					mx = info.maxHp; lastMax[b.key] = mx
				end
				setPara(paras[b.key], b.cn, fmtInt(hp) .. "/" .. (mx and fmtInt(mx) or "?"))
			end)
		end
		task.wait(0.4)
	end
end)

genv.__XmasBossHub = function()
	running = false
	stopFarm()
	pcall(function() hbConn:Disconnect() end)
	pcall(function() Window:Destroy() end)
end
