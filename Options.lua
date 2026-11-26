local addonName, ns = ...

-- In-game options: Esc > Options > AddOns > SealTracker, /st, or the minimap button.
-- Values live in SealTrackerDB.settings (defaults: ns.DEFAULTS in Core.lua). Countdown changes are
-- applied by rebuilding the overlays (ns.ApplySettings) shortly after the last change; in combat the
-- rebuild waits until combat ends.

local APPLY_DELAY = 0.4 -- seconds after the last change, so dragging a slider rebuilds once

local category
local registered = {} -- settings key -> Setting, for "Reset to defaults"
local applyToken = 0

local function QueueApply()
	applyToken = applyToken + 1
	local token = applyToken
	C_Timer.After(APPLY_DELAY, function()
		if token == applyToken then
			ns.ApplySettings()
		end
	end)
end

-- onChange defaults to rebuilding the countdown overlays.
local function Register(key, name, onChange)
	local default = ns.DEFAULTS[key]
	local setting =
		Settings.RegisterAddOnSetting(category, addonName .. "_" .. key, key, ns.settings, type(default), name, default)
	setting:SetValueChangedCallback(onChange or QueueApply)
	registered[key] = setting
	return setting
end

local function AddCheckbox(key, name, tooltip, onChange)
	Settings.CreateCheckbox(category, Register(key, name, onChange), tooltip)
end

local function AddSlider(key, name, minValue, maxValue, unit, tooltip)
	local options = Settings.CreateSliderOptions(minValue, maxValue, 1)
	options:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right, function(value)
		return string.format("%d%s", value, unit)
	end)
	Settings.CreateSlider(category, Register(key, name), options, tooltip)
end

local function AddDropdown(key, name, choices, tooltip)
	local function GetOptions()
		local container = Settings.CreateControlTextContainer()
		for _, choice in ipairs(choices) do
			container:Add(choice[1], choice[2])
		end
		return container:GetData()
	end
	Settings.CreateDropdown(category, Register(key, name), GetOptions, tooltip)
end

local function AddColor(key, name, tooltip)
	Settings.CreateColorSwatch(category, Register(key, name), tooltip)
end

function ns.RegisterOptions()
	local layout
	category, layout = Settings.RegisterVerticalLayoutCategory(addonName)

	local function AddHeader(name)
		layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(name))
	end

	AddCheckbox("enabled", "Show seal timer", "Show the remaining time of your active seal on its action buttons.")
	AddCheckbox(
		"minimapButton",
		"Show minimap button",
		"Click the button to open these options; drag it to move it around the minimap.",
		function()
			ns.UpdateMinimapButton()
		end
	)

	AddHeader("Countdown phases")
	AddSlider(
		"warningAt",
		"Warning phase from",
		2,
		30,
		" s",
		"Seconds left when the countdown switches to the warning size and color."
	)
	AddSlider(
		"finalAt",
		"Final phase from",
		1,
		29,
		" s",
		"Seconds left when the countdown switches to the final size and color. "
			.. "If this is not below the warning phase, the warning phase is skipped."
	)
	AddCheckbox("finalDecimals", "Decimals in final phase", "Show tenths of a second (4.3) in the final phase.")

	AddHeader("Size")
	AddSlider("earlySize", "Early size", 8, 40, "", "Text size before the warning phase.")
	AddSlider("warningSize", "Warning size", 8, 40, "", "Text size in the warning phase.")
	AddSlider("finalSize", "Final size", 8, 40, "", "Text size in the final phase.")

	AddHeader("Color")
	AddColor("earlyColor", "Early color", "Text color before the warning phase.")
	AddColor("warningColor", "Warning color", "Text color in the warning phase.")
	AddColor("finalColor", "Final color", "Text color in the final phase.")

	AddHeader("Text")
	AddDropdown(
		"position",
		"Position",
		{ { "CENTER", "Center" }, { "TOP", "Top" }, { "BOTTOM", "Bottom" } },
		"Where the countdown sits on the action button."
	)
	AddDropdown(
		"outline",
		"Outline",
		{ { "NONE", "None" }, { "OUTLINE", "Thin" }, { "THICKOUTLINE", "Thick" } },
		"Outline around the numbers."
	)
	AddCheckbox("shadow", "Shadow", "Draw a dark drop shadow behind the numbers.")

	layout:AddInitializer(CreateSettingsButtonInitializer("Reset", "Reset to defaults", function()
		for key, setting in pairs(registered) do
			setting:SetValue(ns.DEFAULTS[key])
		end
	end, "Restore every SealTracker option to its default.", true))

	Settings.RegisterAddOnCategory(category)
end

function ns.OpenOptions()
	if category then
		Settings.OpenToCategory(category:GetID())
	end
end

-- Addon compartment (the addons button by the minimap), set in the TOC.
function SealTracker_OpenOptions()
	ns.OpenOptions()
end
