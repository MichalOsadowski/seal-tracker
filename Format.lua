local _, ns = ...

-- Number formatters for the countdown text, each verified on sample numbers at load:
--   "whole"  - "27"  (the game's default aura formatter prints "27 s")
--   "tenths" - "4.3" (for the last seconds)
--
-- Facts measured on the Forever client (1.60.1.71139):
--  * SecondsFormatter always adds a unit ("27 s"), except below SetMillisecondsThreshold, where it
--    prints one decimal and no unit ("4.3", rounded to nearest).
--  * AbbreviatedNumberFormatter breakpoints are { breakpoint, abbreviation, abbreviationIsGlobal,
--    significandDivisor, fractionDivisor }. breakpoint must be > 0. A value >= breakpoint prints as
--    floor(value / significandDivisor) / fractionDivisor .. abbreviation (e.g. 1234 -> "1.2K").
--    Below its lowest breakpoint it prints the raw number ("27.6").
--  * NumericRuleFormatter breakpoints need a `threshold` field; the rest is undocumented.
-- Every attempt is recorded in ns.formatReport for /st debug and the saved log.

---@diagnostic disable: undefined-field
local CANDIDATES = {
	whole = {
		{
			label = "AbbreviatedNumberFormatter, divisors 1, no abbreviation",
			create = function()
				local formatter = C_StringUtil.CreateAbbreviatedNumberFormatter()
				formatter:SetBreakpoints({
					{
						breakpoint = 1,
						abbreviation = "",
						abbreviationIsGlobal = false,
						significandDivisor = 1,
						fractionDivisor = 1,
					},
				})
				return formatter
			end,
		},
		{
			-- Discovery only: if the one above is rejected, the error names the next missing field.
			label = "NumericRuleFormatter threshold guess",
			create = function()
				local formatter = C_StringUtil.CreateNumericRuleFormatter()
				formatter:SetBreakpoints({ { threshold = 1, formatString = "%d" } })
				return formatter
			end,
		},
	},
	tenths = {
		{
			label = "SecondsFormatter, milliseconds threshold",
			create = function(threshold)
				-- Same setup as Blizzard's default aura duration formatter, plus the threshold.
				-- Below the threshold it prints "4.3"; above it, "7 s".
				local formatter = C_StringUtil.CreateSecondsFormatter()
				formatter:SetDefaultAbbreviation(Enum.SecondsFormatterAbbreviation.OneLetter)
				formatter:SetRounding(Enum.SecondsFormatterRounding.Truncate)
				formatter:SetCanRoundUpLastUnit(true)
				formatter:SetMinInterval(Enum.SecondsFormatterInterval.Seconds)
				formatter:SetDesiredUnitCount(1)
				formatter:SetMillisecondsThreshold(threshold)
				return formatter
			end,
		},
	},
}
---@diagnostic enable: undefined-field

-- Sample numbers and the output shape each style must produce. Tenths samples stay below the
-- threshold, the only range where that style is used.
local function CheckFor(styleName, threshold)
	if styleName == "whole" then
		return { samples = { 27, 27.6, 5.2 }, pattern = "^%d+$" }
	end
	return { samples = { threshold - 0.23, threshold * 0.5 + 0.01, 0.83 }, pattern = "^%d+%.%d$" }
end

ns.formatReport = {}
for name in pairs(CANDIDATES) do
	ns.formatReport[name] = { chosen = "game default", tried = {} }
end

local function IsSecret(value)
	return issecretvalue ~= nil and issecretvalue(value)
end

-- Formats the sample numbers. Returns whether every output matches, plus the outputs.
local function TestFormatter(formatter, check)
	local matches, outputs = true, {}
	for _, number in ipairs(check.samples) do
		local ok, text = pcall(formatter.FormatNumber, formatter, number)
		local readable = ok and type(text) == "string" and not IsSecret(text)
		if not (readable and text:match(check.pattern)) then
			matches = false
		end
		outputs[#outputs + 1] = tostring(number) .. "->" .. (readable and ('"' .. text .. '"') or "error")
	end
	return matches, table.concat(outputs, " ")
end

-- Returns a verified formatter for the named style ("whole" or "tenths"), or nil to keep the
-- game's default. threshold: seconds below which "tenths" shows decimals.
function ns.FindFormatter(styleName, threshold)
	threshold = math.max(threshold or 5, 1)
	local report = { chosen = "game default", tried = {} }
	ns.formatReport[styleName] = report
	for _, candidate in ipairs(CANDIDATES[styleName]) do
		local ok, formatter = pcall(candidate.create, threshold)
		if ok and formatter then
			local matches, outputs = TestFormatter(formatter, CheckFor(styleName, threshold))
			report.tried[#report.tried + 1] = candidate.label .. ": " .. outputs .. (matches and "  <-- match" or "")
			if matches then
				report.chosen = candidate.label
				return formatter
			end
		else
			report.tried[#report.tried + 1] = candidate.label .. ": could not create (" .. tostring(formatter) .. ")"
		end
	end
	return nil
end
