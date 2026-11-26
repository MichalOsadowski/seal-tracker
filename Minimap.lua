local addonName, ns = ...

-- Minimap button: click opens the options, drag moves it around the minimap edge.
-- WoW Forever's minimap has no addon compartment, so the TOC's AddonCompartmentFunc alone shows
-- nothing there. Built like the common LibDBIcon button, without the library.

local ICON = "Interface\\Icons\\Ability_ThunderBolt"

local button

local function UpdatePosition()
	local angle = math.rad(ns.settings.minimapAngle)
	local radius = Minimap:GetWidth() / 2 + 5
	button:ClearAllPoints()
	button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

-- While dragging: follow the cursor's angle around the minimap center.
local function OnDragUpdate()
	local centerX, centerY = Minimap:GetCenter()
	local cursorX, cursorY = GetCursorPosition()
	local scale = Minimap:GetEffectiveScale()
	ns.settings.minimapAngle = math.deg(math.atan2(cursorY / scale - centerY, cursorX / scale - centerX))
	UpdatePosition()
end

local function CreateButton()
	button = CreateFrame("Button", "SealTrackerMinimapButton", Minimap)
	button:SetSize(31, 31)
	button:SetFrameStrata("MEDIUM")
	button:SetFrameLevel(Minimap:GetFrameLevel() + 8)
	button:RegisterForClicks("AnyUp")
	button:RegisterForDrag("LeftButton")
	button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

	local background = button:CreateTexture(nil, "BACKGROUND")
	background:SetSize(20, 20)
	background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
	background:SetPoint("TOPLEFT", 7, -5)

	local icon = button:CreateTexture(nil, "ARTWORK")
	icon:SetSize(17, 17)
	icon:SetTexture(ICON)
	icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)
	icon:SetPoint("TOPLEFT", 7, -6)

	local border = button:CreateTexture(nil, "OVERLAY")
	border:SetSize(53, 53)
	border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
	border:SetPoint("TOPLEFT")

	button:SetScript("OnClick", function()
		ns.OpenOptions()
	end)
	button:SetScript("OnDragStart", function(self)
		GameTooltip:Hide()
		self:SetScript("OnUpdate", OnDragUpdate)
	end)
	button:SetScript("OnDragStop", function(self)
		self:SetScript("OnUpdate", nil)
	end)
	button:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:AddLine(addonName)
		GameTooltip:AddLine("Click to open options.", 1, 1, 1)
		GameTooltip:AddLine("Drag to move this button.", 1, 1, 1)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", function()
		GameTooltip:Hide()
	end)
end

-- Shows or hides the button to match the "Show minimap button" option.
function ns.UpdateMinimapButton()
	if not Minimap then
		return
	end
	if ns.settings.minimapButton then
		if not button then
			CreateButton()
		end
		UpdatePosition()
		button:Show()
	elseif button then
		button:Hide()
	end
end
