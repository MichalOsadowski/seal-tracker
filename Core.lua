local addonName, ns = ...

-- SealTracker shows the remaining time of your active Paladin seal on the action button(s) holding it.
--
-- On WoW Forever, seal auras are secret in combat, so this addon never reads the timer itself.
-- Each seal button gets AuraContainers (patch 12.1 API) filtered to that seal's spell IDs.
-- The game draws the real countdown into our text via AuraButton:SetDurationText, colors it from
-- our curves, and hides it when the aura goes away, including cancels and dispels in combat.
--
-- Limits of that API that shape this file:
--  * Aura slots can't be removed, so containers are pooled per seal and parked when unused.
--  * The aura button becomes forbidden after initializeFrame, so all its setup happens there,
--    and changing settings means building new overlays (ns.ApplySettings).
--  * Creating containers in combat isn't safe, so new ones wait until combat ends.

local BAR_BUTTON_PREFIXES = {
	"ActionButton",
	"MultiBarBottomLeftButton",
	"MultiBarBottomRightButton",
	"MultiBarLeftButton",
	"MultiBarRightButton",
	"MultiBar5Button",
	"MultiBar6Button",
	"MultiBar7Button",
}
local OVERLAY_SIZE = 36
local REPOSITION_INTERVAL = 0.2
local LOG_LIMIT = 300
local TEXT_OFFSETS = { CENTER = 0, TOP = 2, BOTTOM = -2 } -- vertical nudge per text position

-- Default settings. Options.lua edits SealTrackerDB.settings in-game.
-- The countdown has three phases: early, warning (from warningAt seconds left) and final (from
-- finalAt). Sizes are in action button units, so they scale with the bar. Colors are "AARRGGBB"
-- hex strings, the format Blizzard's settings color swatch uses.
ns.DEFAULTS = {
	enabled = true,
	warningAt = 10,
	finalAt = 5,
	finalDecimals = true,
	earlySize = 14,
	warningSize = 18,
	finalSize = 22,
	earlyColor = "FFFFFFFF",
	warningColor = "FFFFD100",
	finalColor = "FFFF4040",
	position = "CENTER",
	outline = "OUTLINE",
	shadow = true,
	minimapButton = true,
	minimapAngle = 210, -- degrees around the minimap; set by dragging the button
}

local pools = {} -- seal key -> list of overlays { frames, sealKey, assigned, placed..., blocked }
local tiers = {} -- phases in use, built from settings by BuildTextStyle()
local tierOptions = {} -- tier index -> SetDurationText options
local textStyle = { curves = {} } -- for /st debug
local enabled = false -- true once Enable() has run (paladins only)
local rescanQueued = false
local pendingRescan = false
local pendingApply = false
local reported = {}

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function IsSecret(value)
	return issecretvalue ~= nil and issecretvalue(value)
end

local function Print(fmt, ...)
	print("|cff66ccffSealTracker|r " .. string.format(fmt, ...))
end

local function AddToLog(message)
	local log = SealTrackerDB and SealTrackerDB.log
	if not log then
		return
	end
	log[#log + 1] = string.format("%s %s %s", date("%H:%M:%S"), InCombatLockdown() and "[combat]" or "[-]", message)
	while #log > LOG_LIMIT do
		table.remove(log, 1)
	end
end

-- Reports each distinct error once (chat + saved log), so a failing API can't spam.
local function Report(label, err)
	local message = label .. ": " .. tostring(err)
	if reported[message] then
		return
	end
	reported[message] = true
	Print("%s", message)
	AddToLog(message)
end

local function Try(label, fn, ...)
	local ok, a, b = pcall(fn, ...)
	if not ok then
		Report(label, a)
	end
	return ok, a, b
end

local function SealKey(spellID)
	if IsSecret(spellID) or type(spellID) ~= "number" then
		return nil
	end
	return ns.SEAL_BY_ID[spellID]
end

local function HexToRGB(hex)
	local ok, color = pcall(CreateColorFromHexString, hex)
	if ok and color then
		return color:GetRGB()
	end
	return 1, 1, 1
end

-- Fills in missing or mistyped values from ns.DEFAULTS and exposes the table as ns.settings.
local function LoadSettings()
	SealTrackerDB.settings = SealTrackerDB.settings or {}
	local settings = SealTrackerDB.settings
	for key, default in pairs(ns.DEFAULTS) do
		if type(settings[key]) ~= type(default) then
			settings[key] = default
		end
	end
	ns.settings = settings
end

---------------------------------------------------------------------------
-- Finding seal buttons
---------------------------------------------------------------------------

local function SealOnButton(button)
	local slot = button.action
	if type(slot) ~= "number" or slot <= 0 then
		return nil
	end
	local actionType, id = GetActionInfo(slot)
	if actionType ~= "spell" and actionType ~= "macro" then
		return nil
	end
	local key = SealKey(id)
	if not key and actionType == "macro" then
		local ok, macroSpell = pcall(GetMacroSpell, id)
		key = ok and SealKey(macroSpell) or nil
	end
	return key
end

-- Returns seal key -> list of default action buttons that hold that seal.
local function FindSealButtons()
	local found = {}
	for _, prefix in ipairs(BAR_BUTTON_PREFIXES) do
		for i = 1, 12 do
			local button = _G[prefix .. i]
			local key = button and SealOnButton(button)
			if key then
				found[key] = found[key] or {}
				table.insert(found[key], button)
			end
		end
	end
	return found
end

---------------------------------------------------------------------------
-- Countdown text style (phases, number format, color curves)
---------------------------------------------------------------------------

-- There is no size curve in the API, so each phase is its own countdown text stacked on the
-- button, and its color curve makes it fully transparent outside its window [from, to).
-- Returns the non-empty phases and the start of the final phase.
local function CurrentTiers()
	local settings = ns.settings
	local warningAt = settings.warningAt
	local finalAt = math.min(settings.finalAt, warningAt)
	local phases = {
		{ from = warningAt, size = settings.earlySize, color = settings.earlyColor, format = "whole" },
		{
			from = finalAt,
			to = warningAt,
			size = settings.warningSize,
			color = settings.warningColor,
			format = "whole",
		},
		{
			from = 0,
			to = finalAt,
			size = settings.finalSize,
			color = settings.finalColor,
			format = settings.finalDecimals and "tenths" or "whole",
		},
	}
	local result = {}
	for _, tier in ipairs(phases) do
		if not tier.to or tier.to > tier.from then
			tier.r, tier.g, tier.b = HexToRGB(tier.color)
			result[#result + 1] = tier
		end
	end
	return result, finalAt
end

-- Step curve: fully visible in [from, to), fully transparent elsewhere.
-- (CreateColor's ColorMixin is what the game accepts as colorRGBA; the annotations disagree.)
---@diagnostic disable: param-type-mismatch
local function BuildTierCurve(tier)
	local curve = C_CurveUtil.CreateColorCurve()
	curve:SetType(Enum.LuaCurveType.Step)
	if tier.from > 0 then
		curve:AddPoint(0, CreateColor(tier.r, tier.g, tier.b, 0))
	end
	curve:AddPoint(tier.from, CreateColor(tier.r, tier.g, tier.b, 1))
	if tier.to then
		curve:AddPoint(tier.to, CreateColor(tier.r, tier.g, tier.b, 0))
	end
	return curve
end
---@diagnostic enable: param-type-mismatch

local function BuildTextStyle()
	local finalAt
	tiers, finalAt = CurrentTiers()
	wipe(tierOptions)
	wipe(textStyle.curves)

	-- Format.lua finds formatters for "27" and "4.3"; nil means the game's default ("27 s").
	local okWhole, whole = Try("find whole formatter", ns.FindFormatter, "whole")
	local okTenths, tenths = Try("find tenths formatter", ns.FindFormatter, "tenths", finalAt)
	local formatters = { whole = okWhole and whole or nil, tenths = okTenths and tenths or nil }

	---@diagnostic disable-next-line: undefined-field
	local bindings = Enum.DurationTextBindingProperty
	local remaining = bindings and bindings.RemainingDuration or 0
	local okCurves = Try("build color curves", function()
		for i, tier in ipairs(tiers) do
			textStyle.curves[i] = BuildTierCurve(tier)
		end
	end)
	if okCurves then
		for i, tier in ipairs(tiers) do
			tierOptions[i] = {
				textFormatter = formatters[tier.format] or formatters.whole,
				textColor = { curve = textStyle.curves[i], property = remaining },
			}
		end
	else
		-- Without curves the phases can't hide each other, so fall back to one plain countdown.
		tiers = { tiers[1] }
		tierOptions[1] = formatters.whole and { textFormatter = formatters.whole } or nil
	end

	-- Saved so format problems can be diagnosed from the SavedVariables file after a /reload.
	for _, styleName in ipairs({ "whole", "tenths" }) do
		local report = ns.formatReport[styleName]
		AddToLog(string.format("format %s: %s", styleName, report.chosen))
		for _, line in ipairs(report.tried) do
			AddToLog("  tried " .. line)
		end
	end
end

---------------------------------------------------------------------------
-- Overlays (one AuraContainer per phase, stacked over a seal button)
---------------------------------------------------------------------------

local function InitAuraButton(auraButton, container, tier, options, isFirst)
	local settings = ns.settings
	Try("aura button size", function()
		auraButton:SetSize(OVERLAY_SIZE, OVERLAY_SIZE)
		auraButton:ClearAllPoints()
		auraButton:SetPoint("CENTER", container, "CENTER")
	end)
	-- Clicks must reach the action button underneath.
	Try("aura button mouse", auraButton.EnableMouse, auraButton, false)
	local ok, text = Try("aura button text", auraButton.CreateFontString, auraButton, nil, "OVERLAY")
	if not (ok and text) then
		return
	end
	text:SetFont(STANDARD_TEXT_FONT, tier.size, settings.outline == "NONE" and "" or settings.outline)
	if settings.shadow then
		text:SetShadowOffset(1, -1)
		text:SetShadowColor(0, 0, 0, 1)
	else
		text:SetShadowOffset(0, 0)
	end
	local position = TEXT_OFFSETS[settings.position] and settings.position or "CENTER"
	text:SetPoint(position, auraButton, position, 0, TEXT_OFFSETS[position])
	text:SetTextColor(tier.r, tier.g, tier.b)
	if options and Try("SetDurationText styled", auraButton.SetDurationText, auraButton, text, options) then
		return
	end
	-- Styling refused: only the first phase shows a plain countdown, so phases never overlap.
	if isFirst then
		Try("SetDurationText", auraButton.SetDurationText, auraButton, text)
	end
end

local function CreateTierContainer(sealKey, tierIndex)
	local ok, container =
		Try("create AuraContainer", CreateFrame, "AuraContainer", nil, UIParent, "CustomAuraContainerTemplate")
	if not (ok and container) then
		return nil
	end
	container:SetSize(OVERLAY_SIZE, OVERLAY_SIZE)
	-- Parked off-screen (not hidden) until placed: setup was only tested on shown containers.
	container:SetPoint("CENTER", UIParent, "BOTTOMLEFT", -1000, -1000)
	Try("SetUnit", container.SetUnit, container, "player")
	local tier, options = tiers[tierIndex], tierOptions[tierIndex]
	local okSlot = Try("AddAuraSlot", container.AddAuraSlot, container, "seal", "HELPFUL|PLAYER", {
		candidateFilters = { includeSpellIDs = ns.INCLUDE_IDS[sealKey] },
		initializeFrame = function(auraButton)
			InitAuraButton(auraButton, container, tier, options, tierIndex == 1)
		end,
	})
	if not okSlot then
		container:Hide()
		return nil
	end
	return container
end

local function CreateOverlay(sealKey)
	local frames = {}
	for tierIndex = 1, #tiers do
		local container = CreateTierContainer(sealKey, tierIndex)
		if not container then
			for _, frame in ipairs(frames) do
				frame:Hide()
			end
			return nil
		end
		frames[tierIndex] = container
	end
	return { frames = frames, sealKey = sealKey }
end

-- Puts the overlay on top of its assigned button, or hides it. Returns false if the game refused.
local function PlaceOverlay(overlay, force)
	local button = overlay.assigned
	local cx, cy, scale, visible
	if button then
		cx, cy = button:GetCenter()
		visible = button:IsVisible() and type(cx) == "number" and not IsSecret(cx) and not IsSecret(cy)
		if visible then
			scale = button:GetEffectiveScale() / UIParent:GetEffectiveScale()
		end
	end
	visible = visible == true
	if
		not force
		and overlay.placedButton == button
		and overlay.placedVisible == visible
		and (not visible or (overlay.placedX == cx and overlay.placedY == cy and overlay.placedScale == scale))
	then
		return true
	end

	local ok = Try("place overlay", function()
		for tierIndex, frame in ipairs(overlay.frames) do
			if not visible then
				frame:Hide()
			else
				-- With the container at the button's effective scale, the button's own center
				-- coordinates are exactly the right offsets from UIParent's bottom-left corner.
				frame:SetScale(scale)
				frame:SetFrameStrata(button:GetFrameStrata())
				frame:SetFrameLevel(button:GetFrameLevel() + 10 + tierIndex)
				frame:ClearAllPoints()
				frame:SetPoint("CENTER", UIParent, "BOTTOMLEFT", cx, cy)
				if not frame:IsShown() then
					frame:Show()
					-- Hidden containers may miss aura updates; resync when shown again.
					Try("UpdateAllAuras", frame.UpdateAllAuras, frame)
				end
			end
		end
	end)
	if ok then
		overlay.placedButton, overlay.placedVisible = button, visible
		overlay.placedX, overlay.placedY, overlay.placedScale = cx, cy, scale
	end
	return ok
end

local function UpdatePositions(force)
	local inCombat = InCombatLockdown()
	for _, pool in pairs(pools) do
		for _, overlay in ipairs(pool) do
			if not (inCombat and overlay.blocked) then
				if not PlaceOverlay(overlay, force) and inCombat then
					-- Don't hammer a refused call in combat; retry when combat ends.
					overlay.blocked = true
				end
			end
		end
	end
end

local function Rescan()
	rescanQueued = false
	local found = ns.settings.enabled and FindSealButtons() or {}
	for _, seal in ipairs(ns.SEALS) do
		local buttons = found[seal.key] or {}
		local pool = pools[seal.key] or {}
		pools[seal.key] = pool
		for i, button in ipairs(buttons) do
			if not pool[i] then
				if InCombatLockdown() then
					pendingRescan = true
					break
				end
				pool[i] = CreateOverlay(seal.key)
				if not pool[i] then
					break
				end
			end
			pool[i].assigned = button
		end
		for i = #buttons + 1, #pool do
			pool[i].assigned = nil
		end
	end
	UpdatePositions(true)
end

local function QueueRescan()
	if rescanQueued then
		return
	end
	rescanQueued = true
	C_Timer.After(0.1, Rescan)
end

-- Called by Options.lua after settings change. Existing countdown texts can't be restyled once
-- the game owns them, so old overlays are disabled and hidden and new ones are built. The old
-- frames can't be destroyed (no API for it); they cost a little memory until the next /reload.
function ns.ApplySettings()
	if not enabled then
		return
	end
	if InCombatLockdown() then
		pendingApply = true
		return
	end
	pendingApply = false
	for _, pool in pairs(pools) do
		for _, overlay in ipairs(pool) do
			for _, frame in ipairs(overlay.frames) do
				Try("disable old container", frame.SetEnabled, frame, false)
				frame:Hide()
			end
		end
	end
	wipe(pools)
	BuildTextStyle()
	QueueRescan()
end

---------------------------------------------------------------------------
-- Debug report (/st debug)
---------------------------------------------------------------------------

local function Debug(fmt, ...)
	local message = string.format(fmt, ...)
	Print("%s", message)
	AddToLog(message)
end

local function DebugReport()
	local version, build, _, toc = GetBuildInfo()
	local aurasSecret = "?"
	if C_Secrets then
		local ok, value = pcall(C_Secrets.ShouldAurasBeSecret)
		aurasSecret = ok and tostring(value) or "ERR"
	end
	Debug("===== debug =====")
	Debug(
		"%s %s client %s.%s interface %s, aurasSecret=%s, enabled=%s",
		addonName,
		tostring(C_AddOns.GetAddOnMetadata(addonName, "Version")),
		tostring(version),
		tostring(build),
		tostring(toc),
		aurasSecret,
		tostring(ns.settings and ns.settings.enabled)
	)
	local found = FindSealButtons()
	for _, seal in ipairs(ns.SEALS) do
		for _, button in ipairs(found[seal.key] or {}) do
			Debug("button %s holds Seal of %s", button:GetName() or "?", seal.key)
		end
		for i, overlay in ipairs(pools[seal.key] or {}) do
			Debug(
				"overlay %s #%d: on %s, visible=%s, shown=%s, blocked=%s",
				seal.key,
				i,
				overlay.assigned and overlay.assigned:GetName() or "nothing",
				tostring(overlay.placedVisible),
				tostring(overlay.frames[1] and overlay.frames[1]:IsShown()),
				tostring(overlay.blocked == true)
			)
		end
	end
	for _, styleName in ipairs({ "whole", "tenths" }) do
		local report = ns.formatReport[styleName]
		Debug("format %s: %s", styleName, report.chosen)
		for _, line in ipairs(report.tried) do
			Debug("  tried %s", line)
		end
	end
	-- Shows which phase is visible at a few remaining times, to confirm the step curves behave.
	for i, curve in ipairs(textStyle.curves) do
		local alphas = {}
		for _, seconds in ipairs({ 2, 7, 20 }) do
			local ok, _, _, _, alpha = pcall(curve.EvaluateUnpacked, curve, seconds)
			alphas[#alphas + 1] = string.format("%ds=%s", seconds, ok and tostring(alpha) or "ERR")
		end
		Debug("phase %d (size %d, %s) alpha at %s", i, tiers[i].size, tiers[i].format, table.concat(alphas, " "))
	end
	local errors = 0
	for _ in pairs(reported) do
		errors = errors + 1
	end
	Debug(
		"pendingRescan=%s, pendingApply=%s, distinct errors=%d",
		tostring(pendingRescan),
		tostring(pendingApply),
		errors
	)
	Debug("===== end debug =====")
end

---------------------------------------------------------------------------
-- Events and slash command
---------------------------------------------------------------------------

local RESCAN_EVENTS = {
	"PLAYER_ENTERING_WORLD",
	"SPELLS_CHANGED",
	"ACTIONBAR_SLOT_CHANGED",
	"ACTIONBAR_PAGE_CHANGED",
	"UPDATE_BONUS_ACTIONBAR",
	"EDIT_MODE_LAYOUTS_UPDATED",
	"UI_SCALE_CHANGED",
	"DISPLAY_SIZE_CHANGED",
}

local events = CreateFrame("Frame")
local ticker = CreateFrame("Frame")
local sinceUpdate = 0

local function OnTick(_, elapsed)
	sinceUpdate = sinceUpdate + elapsed
	if sinceUpdate >= REPOSITION_INTERVAL then
		sinceUpdate = 0
		UpdatePositions(false)
	end
end

local function Enable()
	enabled = true
	Try("minimap button", ns.UpdateMinimapButton)
	BuildTextStyle()
	for _, event in ipairs(RESCAN_EVENTS) do
		Try("register " .. event, events.RegisterEvent, events, event)
	end
	events:RegisterEvent("PLAYER_REGEN_ENABLED")
	-- Catches bars moving (Edit Mode, other addons) without a dedicated event.
	ticker:SetScript("OnUpdate", OnTick)
	QueueRescan()
end

events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function(_, event, ...)
	if event == "ADDON_LOADED" then
		local loaded = ...
		if loaded == addonName then
			SealTrackerDB = SealTrackerDB or {}
			SealTrackerDB.log = SealTrackerDB.log or {}
			LoadSettings()
			Try("register options", ns.RegisterOptions)
		end
	elseif event == "PLAYER_LOGIN" then
		local _, class = UnitClass("player")
		if class == "PALADIN" then
			Enable()
		end
	elseif event == "PLAYER_REGEN_ENABLED" then
		for _, pool in pairs(pools) do
			for _, overlay in ipairs(pool) do
				overlay.blocked = nil
			end
		end
		if pendingApply then
			ns.ApplySettings()
		elseif pendingRescan then
			pendingRescan = false
			QueueRescan()
		else
			UpdatePositions(true)
		end
	else
		QueueRescan()
	end
end)

SLASH_SEALTRACKER1 = "/st"
SLASH_SEALTRACKER2 = "/seals"
SlashCmdList.SEALTRACKER = function(input)
	local command = strtrim(input or ""):lower()
	if command == "" or command == "options" or command == "config" then
		ns.OpenOptions()
	elseif command == "debug" then
		DebugReport()
	elseif command == "rescan" then
		QueueRescan()
		Print("rescanning action bars")
	elseif command == "clear" then
		wipe(SealTrackerDB.log)
		wipe(reported)
		Print("log cleared")
	else
		Print("commands: /st [options] | debug | rescan | clear")
	end
end
