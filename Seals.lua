local _, ns = ...

-- Seal spell IDs for WoW Forever, lowest rank first. The buff uses the same ID as the spell.
-- Source: method.gg's Forever paladin spell list. Ranks 1-2 of Righteousness and Crusader and
-- rank 1 of Fury were confirmed in-game (client 1.60.1.71139); higher ranks are unverified.
ns.SEALS = {
	{ key = "Righteousness", ids = { 20154, 21084, 20287, 20288, 20289, 20290, 20291, 20292, 20293 } },
	{ key = "Crusader", ids = { 21082, 20162, 20305, 20306, 20307, 20308 } },
	{ key = "Fury", ids = { 1311649, 1311656, 20163, 20419, 20421, 20422, 20423 } },
	{ key = "Wisdom", ids = { 20166, 20356, 20357 } },
	{ key = "Command", ids = { 20375, 20915, 20918, 20919, 20920 } },
	{ key = "Justice", ids = { 20164 } },
	{ key = "Light", ids = { 20165, 20347, 20348, 20349 } },
}

-- spellID -> seal key, e.g. [20293] = "Righteousness"
ns.SEAL_BY_ID = {}
-- seal key -> { [spellID] = true }, the format AuraContainer's includeSpellIDs filter expects
ns.INCLUDE_IDS = {}
for _, seal in ipairs(ns.SEALS) do
	ns.INCLUDE_IDS[seal.key] = {}
	for _, id in ipairs(seal.ids) do
		ns.SEAL_BY_ID[id] = seal.key
		ns.INCLUDE_IDS[seal.key][id] = true
	end
end
