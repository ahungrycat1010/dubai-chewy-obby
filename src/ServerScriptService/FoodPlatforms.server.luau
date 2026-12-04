--[[
	FoodPlatforms (Script in ServerScriptService)

	Makes food models in the Workspace act as obby platforms:

	  Model named "CookiePlatform"  -> squishes when a player lands on it,
	                                   and its "Wrapper" falls to the levels
	                                   below when a player jumps off it.
	  Model named "TteokPlatform"   -> cracks (shake + crumbs + crack sound)
	                                   when a player lands on it. Optionally
	                                   breaks apart and respawns.

	How to set up a platform:
	  1. Import the GLB (Home > Import 3D). Put the imported mesh inside a
	     Model and name the Model "CookiePlatform" or "TteokPlatform".
	  2. Name the food mesh "Body" (if you don't, the biggest part is used).
	  3. Cookie only: a white fluted paper cup "Wrapper" is built for you.
	     To use your own mesh instead, put it in the Model named "Wrapper".
	  4. Optional: add an invisible Part named "Hitbox" that players stand on.
	     If there is none, one is made automatically from the Body's size.

	Optional attributes on the Model (Properties > Attributes > +):
	  LandSoundId   (string)  e.g. "rbxassetid://123"  squish / crack sound
	  JumpSoundId   (string)  sound when the wrapper falls (cookie)
	  BreakAfter    (number)  tteok only: seconds after landing before it
	                          breaks apart (0 = never breaks, default)
	  RespawnTime   (number)  seconds before a wrapper / broken tteok
	                          comes back (default 6)
]]

local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")

local TAG = "FoodPlatform"
local LAND_COOLDOWN = 0.5 -- seconds between land effects on one platform
local JUMP_UP_SPEED = 8 -- upward speed that counts as "jumped off"
local FALLEN_LIFETIME = 10 -- seconds a fallen wrapper stays in the world

local KINDS = {
	CookiePlatform = "Cookie",
	TteokPlatform = "Tteok",
}

-- platform model -> { [Humanoid] = true } of players standing on it
local standing: { [Model]: { [Humanoid]: boolean } } = {}
local info: { [Model]: any } = {}

---------------------------------------------------------------------------
-- helpers
---------------------------------------------------------------------------

local function partsOf(inst: Instance): { BasePart }
	local list = {}
	if inst:IsA("BasePart") then
		table.insert(list, inst)
	end
	for _, d in inst:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(list, d)
		end
	end
	return list
end

local function findBody(model: Model): BasePart?
	local named = model:FindFirstChild("Body", true)
	if named and named:IsA("BasePart") then
		return named
	end
	local best, bestVolume = nil, -1
	for _, part in partsOf(model) do
		local n = part.Name
		local skip = n == "Hitbox" or (part:FindFirstAncestor("Wrapper") ~= nil) or n == "Wrapper"
		if not skip then
			local v = part.Size.X * part.Size.Y * part.Size.Z
			if v > bestVolume then
				best, bestVolume = part, v
			end
		end
	end
	return best
end

-- Builds a white fluted paper cup around the bottom of the body
-- (used when the cookie has no "Wrapper" of its own).
local function buildWrapper(model: Model, body: BasePart): Model
	local wrapper = Instance.new("Model")
	wrapper.Name = "Wrapper"

	local radius = math.max(body.Size.X, body.Size.Z) / 2 + 0.15
	local height = body.Size.Y * 0.45
	local pieces = 20
	local width = (2 * math.pi * radius) / pieces * 1.15
	local baseCF = body.CFrame * CFrame.new(0, -body.Size.Y / 2, 0)

	for i = 1, pieces do
		local angle = (i / pieces) * math.pi * 2
		local flute = Instance.new("Part")
		flute.Name = "Flute"
		flute.Size = Vector3.new(width, height, 0.12)
		flute.Color = (i % 2 == 0) and Color3.fromRGB(255, 255, 255) or Color3.fromRGB(232, 232, 236)
		flute.Material = Enum.Material.SmoothPlastic
		flute.Anchored = true
		flute.CanCollide = false
		-- stand each piece at the rim, tilted outward like a paper cup
		flute.CFrame = baseCF
			* CFrame.Angles(0, angle, 0)
			* CFrame.new(0, height / 2, -radius)
			* CFrame.Angles(math.rad(-18), 0, 0)
		flute.Parent = wrapper
	end

	local bottom = Instance.new("Part")
	bottom.Name = "CupBottom"
	bottom.Shape = Enum.PartType.Cylinder
	bottom.Size = Vector3.new(0.12, radius * 2, radius * 2)
	bottom.Color = Color3.fromRGB(245, 245, 245)
	bottom.Material = Enum.Material.SmoothPlastic
	bottom.Anchored = true
	bottom.CanCollide = false
	bottom.CFrame = baseCF * CFrame.Angles(0, 0, math.rad(90))
	bottom.Parent = wrapper

	wrapper.Parent = model
	return wrapper
end

local function playSound(id: any, parent: Instance)
	if typeof(id) ~= "string" or id == "" then
		return
	end
	local s = Instance.new("Sound")
	s.SoundId = id
	s.Volume = 0.8
	s.Parent = parent
	s:Play()
	Debris:AddItem(s, 5)
end

local function makeCrumbs(body: BasePart, color: Color3): ParticleEmitter
	local att = Instance.new("Attachment")
	att.Name = "CrumbAttachment"
	att.Position = Vector3.new(0, body.Size.Y / 2, 0)
	att.Parent = body

	local p = Instance.new("ParticleEmitter")
	p.Name = "Crumbs"
	p.Enabled = false
	p.Color = ColorSequence.new(color)
	p.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.35),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	p.Lifetime = NumberRange.new(0.5, 0.9)
	p.Speed = NumberRange.new(8, 14)
	p.SpreadAngle = Vector2.new(70, 70)
	p.Acceleration = Vector3.new(0, -40, 0)
	p.Rotation = NumberRange.new(0, 360)
	p.RotSpeed = NumberRange.new(-200, 200)
	p.Parent = att
	return p
end

-- Is this humanoid's root directly above the platform?
local function isOnTop(model: Model, humanoid: Humanoid): boolean
	local root = humanoid.RootPart
	if not root then
		return false
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = { model }
	local reach = root.Size.Y / 2 + humanoid.HipHeight + 1.5
	return workspace:Raycast(root.Position, Vector3.new(0, -reach, 0), params) ~= nil
end

---------------------------------------------------------------------------
-- effects
---------------------------------------------------------------------------

local function squish(model: Model)
	local d = info[model]
	local body: BasePart = d.body
	local size, cf = d.bodySize, d.bodyCFrame
	if d.tween then
		d.tween:Cancel()
	end

	local squashed = Vector3.new(size.X * 1.15, size.Y * 0.7, size.Z * 1.15)
	local drop = (size.Y - squashed.Y) / 2
	local down = TweenService:Create(
		body,
		TweenInfo.new(0.08, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = squashed, CFrame = cf * CFrame.new(0, -drop, 0) }
	)
	local back = TweenService:Create(
		body,
		TweenInfo.new(0.6, Enum.EasingStyle.Elastic, Enum.EasingDirection.Out),
		{ Size = size, CFrame = cf }
	)
	d.tween = down
	down.Completed:Once(function(state)
		if state == Enum.PlaybackState.Completed then
			d.tween = back
			back:Play()
		end
	end)
	down:Play()
	d.crumbs:Emit(12)
	playSound(model:GetAttribute("LandSoundId"), body)
end

local function restoreParts(parts: { BasePart }, saved: { [BasePart]: { number } })
	for _, p in parts do
		local s = saved[p]
		if s then
			p.Transparency = s[1]
			p.CanCollide = s[2] == 1
		end
	end
end

local function hideParts(parts: { BasePart }): { [BasePart]: { number } }
	local saved = {}
	for _, p in parts do
		saved[p] = { p.Transparency, p.CanCollide and 1 or 0 }
		p.Transparency = 1
		p.CanCollide = false
	end
	return saved
end

local function dropWrapper(model: Model)
	local d = info[model]
	local wrapper = d.wrapper
	if not wrapper or model:GetAttribute("WrapperDropped") then
		return
	end
	model:SetAttribute("WrapperDropped", true)

	-- A copy falls; the original hides and comes back later for the next player.
	local fallen = wrapper:Clone()
	fallen.Name = "FallenWrapper"
	local fallenParts = partsOf(fallen)
	if fallen:IsA("Model") and #fallenParts > 1 then
		local root = fallenParts[1]
		for i = 2, #fallenParts do
			local w = Instance.new("WeldConstraint")
			w.Part0, w.Part1 = root, fallenParts[i]
			w.Parent = root
		end
	end
	for _, p in fallenParts do
		p.Anchored = false
		p.CanCollide = true
		p.Massless = false
	end
	fallen.Parent = workspace
	local main = fallenParts[1]
	if main then
		pcall(function()
			main:SetNetworkOwner(nil)
		end)
		main.AssemblyLinearVelocity = Vector3.new(math.random(-6, 6), 4, math.random(-6, 6))
		main.AssemblyAngularVelocity = Vector3.new(math.random(-5, 5), math.random(-8, 8), math.random(-5, 5))
	end
	Debris:AddItem(fallen, FALLEN_LIFETIME)
	playSound(model:GetAttribute("JumpSoundId"), d.body)

	local saved = hideParts(d.wrapperParts)
	task.delay(model:GetAttribute("RespawnTime") or 6, function()
		if model.Parent then
			restoreParts(d.wrapperParts, saved)
			model:SetAttribute("WrapperDropped", false)
		end
	end)
end

local function crack(model: Model)
	local d = info[model]
	local body: BasePart = d.body
	local cf = d.bodyCFrame
	if d.breaking then
		return
	end

	-- quick shake
	task.spawn(function()
		for i = 1, 6 do
			local a = (i % 2 == 0) and 1 or -1
			body.CFrame = cf * CFrame.new(a * 0.12, 0, 0) * CFrame.Angles(0, 0, math.rad(a * 2))
			task.wait(0.03)
		end
		body.CFrame = cf
	end)

	-- darken for a moment so the hit is visible
	local original = body.Color
	body.Color = original:Lerp(Color3.new(0.25, 0.15, 0.05), 0.35)
	TweenService:Create(body, TweenInfo.new(0.5), { Color = original }):Play()

	d.crumbs:Emit(20)
	playSound(model:GetAttribute("LandSoundId"), body)

	-- optional: break apart, then respawn
	local breakAfter = model:GetAttribute("BreakAfter")
	if typeof(breakAfter) == "number" and breakAfter > 0 then
		d.breaking = true
		task.delay(breakAfter, function()
			if not model.Parent then
				return
			end
			d.crumbs:Emit(40)
			local all = { body, d.hitbox }
			local saved = hideParts(all)
			d.hitbox.Transparency = 1
			task.delay(model:GetAttribute("RespawnTime") or 6, function()
				if model.Parent then
					restoreParts(all, saved)
					d.hitbox.Transparency = 1
					d.breaking = false
				end
			end)
		end)
	end
end

---------------------------------------------------------------------------
-- setup
---------------------------------------------------------------------------

local function setup(model: Instance)
	if not model:IsA("Model") or info[model] then
		return
	end
	local kind = KINDS[model.Name]
	if not kind then
		return
	end
	local body = findBody(model)
	if not body then
		warn("[FoodPlatforms] No part found in", model:GetFullName())
		return
	end

	for _, p in partsOf(model) do
		p.Anchored = true
	end

	local hitbox = model:FindFirstChild("Hitbox")
	if not (hitbox and hitbox:IsA("BasePart")) then
		hitbox = Instance.new("Part")
		hitbox.Name = "Hitbox"
		hitbox.Size = body.Size
		hitbox.CFrame = body.CFrame
		hitbox.Transparency = 1
		hitbox.Anchored = true
		hitbox.CanCollide = true
		hitbox.Parent = model
	end
	-- the mesh only looks squishy; players stand on the steady hitbox
	body.CanCollide = false

	local wrapper = model:FindFirstChild("Wrapper")
	if not wrapper and kind == "Cookie" then
		wrapper = buildWrapper(model, body)
	end
	local d = {
		kind = kind,
		body = body,
		bodySize = body.Size,
		bodyCFrame = body.CFrame,
		hitbox = hitbox,
		wrapper = wrapper,
		wrapperParts = wrapper and partsOf(wrapper) or {},
		lastLand = 0,
		crumbs = makeCrumbs(
			body,
			kind == "Cookie" and Color3.fromRGB(110, 60, 30) or Color3.fromRGB(214, 150, 60)
		),
	}
	info[model] = d
	standing[model] = {}

	hitbox.Touched:Connect(function(hit)
		local character = hit.Parent
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		if not humanoid or humanoid.Health <= 0 then
			return
		end
		if standing[model][humanoid] or not isOnTop(model, humanoid) then
			return
		end
		standing[model][humanoid] = true

		local now = os.clock()
		if now - d.lastLand < LAND_COOLDOWN then
			return
		end
		d.lastLand = now
		if kind == "Cookie" then
			squish(model)
		else
			crack(model)
		end
	end)

	model.Destroying:Connect(function()
		info[model] = nil
		standing[model] = nil
	end)
end

-- Every frame: notice players leaving a platform, and whether they jumped.
RunService.Heartbeat:Connect(function()
	for model, set in standing do
		for humanoid in set do
			local root = humanoid.RootPart
			if not root or humanoid.Health <= 0 or not humanoid.Parent then
				set[humanoid] = nil
			elseif not isOnTop(model, humanoid) then
				set[humanoid] = nil
				local d = info[model]
				if d and d.kind == "Cookie" and root.AssemblyLinearVelocity.Y > JUMP_UP_SPEED then
					dropWrapper(model)
				end
			end
		end
	end
end)

-- Find platforms by name (and by tag, if you prefer tagging them).
for _, inst in workspace:GetDescendants() do
	setup(inst)
end
workspace.DescendantAdded:Connect(function(inst)
	if KINDS[inst.Name] then
		task.defer(setup, inst) -- wait for its children to load
	end
end)
for _, inst in CollectionService:GetTagged(TAG) do
	setup(inst)
end
CollectionService:GetInstanceAddedSignal(TAG):Connect(setup)
