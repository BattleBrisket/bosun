local _, addon = ...
local Filters = {}

Filters.DPS_TYPES = { caster = { spellID = 133 }, melee = { spellID = 1752 } }
local meleeSpecs = { [70] = true, [71] = true, [72] = true, [103] = true, [251] = true, [252] = true,
  [255] = true, [259] = true, [260] = true, [261] = true, [263] = true, [269] = true, [577] = true }
local classDpsTypes = { [1] = "melee", [2] = "melee", [4] = "melee", [6] = "melee", [10] = "melee",
  [5] = "caster", [8] = "caster", [9] = "caster", [13] = "caster" }

local function readable(value)
  if type(addon) == "table" and type(addon.IsSecret) == "function" and addon.IsSecret(value) then return nil end
  return value
end

local function dpsType(member, isPlayer)
  local role = readable(member.role)
  local specID = readable(member.specID)
  if role ~= "TANK" and role ~= "HEALER" and role ~= "DAMAGER" then
    role = nil
    if not isPlayer and type(specID) == "number" and type(GetSpecializationInfoByID) == "function" then
      local ok, _, _, _, _, specRole = pcall(GetSpecializationInfoByID, specID)
      if ok then role = readable(specRole) end
    end
  end
  if role == "TANK" or role == "HEALER" then return "other" end
  if role ~= "DAMAGER" then return nil end
  if type(specID) == "number" then return meleeSpecs[specID] and "melee" or "caster" end
  local classID = readable(member.classID)
  return type(classID) == "number" and classDpsTypes[classID] or nil
end

local function groupDpsMatches(entry, members, player)
  if (entry.dps ~= "caster" and entry.dps ~= "melee") or (entry.state ~= "any" and entry.state ~= "only") then return false end
  local found, unresolved = false, false
  local function inspect(member, isPlayer)
    local kind = type(member) == "table" and dpsType(member, isPlayer) or nil
    if kind == entry.dps then found = true
    elseif kind == nil or (kind ~= "other" and kind ~= entry.dps) then unresolved = true end
  end
  for _, member in ipairs(members or {}) do inspect(member, false) end
  if player then inspect(player, true) end
  return found and (entry.state == "any" or not unresolved)
end

-- This ordered table is the single source for individual and catch-all CC filters.
Filters.CC = {
  { id = "freezingtrap", name = "Freezing Trap", classID = 3, spellID = 187650, common = true },
  { id = "sap", name = "Sap", classID = 4, spellID = 6770, common = true, limit = "out of combat" },
  { id = "polymorph", name = "Polymorph", classID = 8, spellID = 118, common = true },
  { id = "fear", name = "Fear", classID = 9, spellID = 5782, common = true },
  { id = "paralysis", name = "Paralysis", classID = 10, spellID = 115078, common = true },
  { id = "hex", name = "Hex", classID = 7, spellID = 51514, talent = true, common = true },
  { id = "imprison", name = "Imprison", classID = 12, spellID = 217832, talent = true, common = true },
  { id = "sleepwalk", name = "Sleep Walk", classID = 13, spellID = 360806, talent = true, common = true },
  { id = "banish", name = "Banish", classID = 9, spellID = 710, talent = true, limit = "demons, aberrations, elementals" },
  { id = "mindcontrol", name = "Mind Control", classID = 5, spellID = 605, talent = true, limit = "some creature types" },
  { id = "shacklehorror", name = "Shackle Horror", classID = 5, spellID = 9484, talent = true, limit = "undead, aberrations" },
  { id = "turnevil", name = "Turn Evil", classID = 2, spellID = 10326, talent = true, limit = "undead, aberrations, demons" },
  { id = "hibernate", name = "Hibernate", classID = 11, spellID = 2637, talent = true, limit = "beasts, dragonkin" },
  { id = "controlundead", name = "Control Undead", classID = 6, spellID = 111673, talent = true, limit = "undead" },
}

Filters.ccByID = {}
local commonCC = {}
for _, entry in ipairs(Filters.CC) do
  Filters.ccByID[entry.id] = entry
  if entry.common then commonCC[#commonCC + 1] = { cc = entry.id } end
end

Filters.GROUPS = {
  hardcc = {
    label = "Any common hard CC",
    spellID = 118,
    description = "A long single-target CC that works on most enemies, like Polymorph. Counts your class too.",
    entries = commonCC,
  },
}

-- These ordered tables are the single source for dispel selectors and their capabilities.
-- form: tooltips show a class's healer and non-healer versions of a dispel as one row with this name.
Filters.DISPELS = {
  { id = "curse", label = "Curse dispel", spellID = 475, description = "Removes a curse from a group member." },
  { id = "poison", label = "Poison dispel", spellID = 213644, description = "Removes a poison from a group member." },
  { id = "disease", label = "Disease dispel", spellID = 213634, description = "Removes a disease from a group member." },
  { id = "enrage", label = "Enrage removal", spellID = 2908, description = "Removes an Enrage effect from an enemy." },
  { id = "magic", label = "Enemy magic dispel", spellID = 370, description = "Removes a magic buff from an enemy.", excluded = { { classID = 9, name = "Devour Magic", note = "Felhunter pet" } } },
}

Filters.ABILITIES = {
  { id = "removecurse", name = "Remove Curse", classID = 8, spellID = 475, talent = true, removes = { curse = true } },
  { id = "removecorruption", name = "Remove Corruption", form = "Remove Corruption/Nature's Cure", classID = 11, specs = { 102, 103, 104 }, spellID = 2782, talent = true, removes = { curse = true, poison = true } },
  { id = "improvednaturescure", name = "Improved Nature's Cure", form = "Remove Corruption/Nature's Cure", classID = 11, specs = { 105 }, spellID = 392378, talent = true, removes = { curse = true, poison = true } },
  { id = "cleansespirit", name = "Cleanse Spirit", form = "Cleanse/Purify Spirit", classID = 7, specs = { 262, 263 }, spellID = 51886, talent = true, removes = { curse = true } },
  { id = "improvedpurifyspirit", name = "Improved Purify Spirit", form = "Cleanse/Purify Spirit", classID = 7, specs = { 264 }, spellID = 383016, talent = true, removes = { curse = true } },
  { id = "poisoncleansingtotem", name = "Poison Cleansing Totem", classID = 7, spellID = 383013, talent = true, removes = { poison = true }, note = "totem" },
  { id = "cauterizingflame", name = "Cauterizing Flame", classID = 13, spellID = 374251, talent = true, removes = { curse = true, poison = true, disease = true } },
  { id = "expunge", name = "Expunge", classID = 13, specs = { 1467, 1473 }, spellID = 365585, talent = true, removes = { poison = true } },
  { id = "naturalize", name = "Naturalize", classID = 13, specs = { 1468 }, spellID = 360823, removes = { poison = true } },
  { id = "cleansetoxins", name = "Cleanse Toxins", form = "Cleanse", classID = 2, specs = { 66, 70 }, spellID = 213644, talent = true, removes = { poison = true, disease = true } },
  { id = "improvedcleanse", name = "Improved Cleanse", form = "Cleanse", classID = 2, specs = { 65 }, spellID = 393024, talent = true, removes = { poison = true, disease = true } },
  { id = "detox", name = "Detox", form = "Detox", classID = 10, specs = { 268, 269 }, spellID = 218164, talent = true, removes = { poison = true, disease = true } },
  { id = "improveddetox", name = "Improved Detox", form = "Detox", classID = 10, specs = { 270 }, spellID = 388874, talent = true, removes = { poison = true, disease = true } },
  { id = "purifydisease", name = "Purify Disease", form = "Purify", classID = 5, specs = { 258 }, spellID = 213634, talent = true, removes = { disease = true } },
  { id = "improvedpurify", name = "Improved Purify", form = "Purify", classID = 5, specs = { 256, 257 }, spellID = 390632, talent = true, removes = { disease = true } },
  { id = "soothe", name = "Soothe", classID = 11, spellID = 2908, talent = true, removes = { enrage = true } },
  { id = "tranquilizingshot", name = "Tranquilizing Shot", classID = 3, spellID = 19801, talent = true, removes = { enrage = true, magic = true } },
  { id = "shiv", name = "Shiv", classID = 4, spellID = 5938, talent = true, removes = { enrage = true } },
  { id = "overawe", name = "Overawe", classID = 13, spellID = 374346, talent = true, removes = { enrage = true }, note = "with Oppressing Roar" },
  { id = "purge", name = "Purge", classID = 7, spellID = 370, talent = true, removes = { magic = true } },
  { id = "greaterpurge", name = "Greater Purge", classID = 7, spellID = 378773, talent = true, removes = { magic = true } },
  { id = "dispelmagic", name = "Dispel Magic", classID = 5, spellID = 528, talent = true, removes = { magic = true } },
  { id = "spellsteal", name = "Spellsteal", classID = 8, spellID = 30449, talent = true, removes = { magic = true } },
  { id = "consumemagic", name = "Consume Magic", classID = 12, spellID = 278326, talent = true, removes = { magic = true } },
}

Filters.dispelByID = {}
for _, entry in ipairs(Filters.DISPELS) do Filters.dispelByID[entry.id] = entry end

function Filters.talentSpellIDs(classID)
  local result, seen = {}, {}
  for _, entries in ipairs({ Filters.CC, Filters.ABILITIES }) do
    for _, entry in ipairs(entries) do
      if entry.talent and (classID == nil or entry.classID == classID) and not seen[entry.spellID] then
        seen[entry.spellID] = true
        result[#result + 1] = entry.spellID
      end
    end
  end
  return result
end

function Filters.classHasTalent(classID)
  for _, entries in ipairs({ Filters.CC, Filters.ABILITIES }) do
    for _, entry in ipairs(entries) do
      if entry.classID == classID and entry.talent then return true end
    end
  end
  return false
end

local function includes(values, value)
  if type(values) ~= "table" or next(values) == nil then return true end
  if values[value] == true then return true end
  for _, candidate in pairs(values) do if candidate == value then return true end end
  return false
end

local function groupID(message, context, groups)
  local scope = message.scope or {}
  if scope.kind ~= "global" then return nil end
  if scope.group then return scope.group end
  local available = groups or (type(context) == "table" and context.groups) or {}
  local first, firstID
  for id, group in pairs(available) do
    -- A group opened by hand never adopts a callout without a group.
    if type(group) == "table" and not group.manual and (not first or (group.order or 0) < (first.order or 0)) then
      first = group
      firstID = group.id or id
    end
  end
  return firstID
end
Filters.groupID = groupID

local function groupsFrom(context, groups)
  return groups or (type(context) == "table" and context.groups) or {}
end

local function messageGroup(message, context, groups)
  local id = groupID(message, context, groups)
  local available = groupsFrom(context, groups)
  -- Keep the standalone matcher usable for pre-v5 callers that do not pass
  -- a group collection. Runtime callers always provide groups, so persisted
  -- global callouts remain governed solely by their group.
  if not id and next(available) == nil then
    return { id = "legacy", order = 0, contentTypes = message.scope and message.scope.contentTypes or {} }, "legacy"
  end
  if not id then return nil, id end
  local group = available[id]
  return group, id
end

-- A group switched off turns off all of its callouts.
function Filters.groupOff(message, context, groups)
  local group = messageGroup(message, context, groups)
  return group ~= nil and group.off == true
end

local function abilityApplies(ability, member)
  if ability.classID ~= member.classID then return false end
  if ability.specs then
    if member.specID == nil then return nil end
    if not includes(ability.specs, member.specID) then return false end
  end
  if not ability.talent then return true end
  if member.talents == true then return true end
  if type(member.talents) == "table" then return member.talents[ability.spellID] end
  return nil
end

function Filters.dispelStatus(dispelID, member)
  if not Filters.dispelByID[dispelID] or type(member) ~= "table" then return "unknown" end
  local unknown = false
  for _, ability in ipairs(Filters.ABILITIES) do
    if ability.removes[dispelID] then
      local applies = abilityApplies(ability, member)
      if applies == true then return "yes" end
      if applies == nil then unknown = true end
    end
  end
  return unknown and "unknown" or "no"
end

-- A member with an unknown spec only matches a class-only entry.
function Filters.entryMatches(entry, member)
  if type(entry) ~= "table" or type(member) ~= "table" then return false end
  if entry.group ~= nil then
    local group = type(entry.group) == "string" and Filters.GROUPS[entry.group]
    if not group then return false end
    for _, groupEntry in ipairs(group.entries) do
      if Filters.entryMatches(groupEntry, member) then return true end
    end
    return false
  end
  if entry.cc ~= nil then
    local cc = type(entry.cc) == "string" and Filters.ccByID[entry.cc]
    if not cc or member.classID ~= cc.classID then return false end
    if not cc.talent then return entry.state ~= "unselected" end
    if entry.state == "unselected" then
      return type(member.talents) == "table" and member.talents[cc.spellID] == false
    end
    return member.talents == true or (type(member.talents) == "table" and member.talents[cc.spellID] == true)
  end
  if entry.dispel ~= nil then
    if not Filters.dispelByID[entry.dispel] then return false end
    local status = Filters.dispelStatus(entry.dispel, member)
    return (entry.state == "any" and status == "yes") or (entry.state == "none" and status == "no")
  end
  return type(entry.classID) == "number" and member.classID == entry.classID
    and (entry.specID == nil or member.specID == entry.specID)
end

-- filters.party is a list of class/spec, group, or CC entries. It applies when a
-- member matches any entry; a nil specID means any spec of that class.
local function partyMatches(entries, members)
  if type(entries) ~= "table" or #entries == 0 then return true end
  for _, member in ipairs(members or {}) do
    for _, entry in ipairs(entries) do
      if Filters.entryMatches(entry, member) then return true end
    end
  end
  return false
end
Filters.partyMatches = partyMatches

function Filters.partyEntryMatches(entry, members, player)
  if type(entry) ~= "table" then return false end
  if entry.dps ~= nil then return groupDpsMatches(entry, members, player) end
  if entry.dispel ~= nil and entry.state == "none" then
    if not Filters.dispelByID[entry.dispel] then return false end
    local everyone = {}
    for _, member in ipairs(members or {}) do everyone[#everyone + 1] = member end
    if player then everyone[#everyone + 1] = player end
    for _, member in ipairs(everyone) do
      if Filters.dispelStatus(entry.dispel, member) ~= "no" then return false end
    end
    return true
  end
  if entry.classID ~= nil then
    for _, member in ipairs(members or {}) do if Filters.entryMatches(entry, member) then return true end end
    return false
  end
  for _, member in ipairs(members or {}) do if Filters.entryMatches(entry, member) then return true end end
  return player ~= nil and Filters.entryMatches(entry, player)
end

-- What the group can do, in terms of the "When my group has" choices. Each
-- answer comes from the filters' own matching, so the two always agree.
--   dps: caster and melee, each "only", "any" or nil
--   cc, dispels: by ID, "yes", "no" or "unknown"; a CC whose class is absent
--     has no entry, and "no" means its talent is not taken
function Filters.summary(members, player)
  local result = { dps = {}, cc = {}, dispels = {} }
  local function has(entry) return Filters.partyEntryMatches(entry, members, player) end
  for kind in pairs(Filters.DPS_TYPES) do
    result.dps[kind] = has({ dps = kind, state = "only" }) and "only" or has({ dps = kind, state = "any" }) and "any" or nil
  end
  local everyone = { player }
  for _, member in ipairs(members or {}) do everyone[#everyone + 1] = member end
  for _, cc in ipairs(Filters.CC) do
    if has({ cc = cc.id, state = "selected" }) then
      result.cc[cc.id] = "yes"
    else
      for _, member in ipairs(everyone) do
        if member.classID == cc.classID then
          local untaken = Filters.entryMatches({ cc = cc.id, state = "unselected" }, member)
          if not untaken then result.cc[cc.id] = "unknown"; break end
          result.cc[cc.id] = "no"
        end
      end
    end
  end
  for _, dispel in ipairs(Filters.DISPELS) do
    result.dispels[dispel.id] = has({ dispel = dispel.id, state = "any" }) and "yes"
      or has({ dispel = dispel.id, state = "none" }) and "no" or "unknown"
  end
  return result
end

function Filters.matches(message, context, groups)
  if type(message) ~= "table" then return false, "invalid message" end
  context = context or {}
  if message.enabled == false then return false, "disabled" end
  if Filters.groupOff(message, context, groups) then return false, "group off" end
  local scope = type(message.scope) == "table" and message.scope or {}
  -- An opened collection lists all of its callouts, whatever their filters.
  if context.collection ~= nil then
    if scope.kind == "global" and scope.group == context.collection then return true end
    return false, "collection"
  end
  if scope.kind == "instance" then
    if scope.instanceID == nil or context.instanceID == nil then return false, "instance" end
    local scopeID = scope.instanceID
    if type(addon) == "table" and addon.IsForever and addon.ForeverCatalog then
      scopeID = addon.ForeverCatalog.resolve(scopeID) or scopeID
    end
    if tostring(scopeID) ~= tostring(context.instanceID) then return false, "instance" end
    -- A callout for some of a raid's bosses shows while one of them may be
    -- next. context.bosses is nil when that is unknown: then all show.
    if type(scope.bosses) == "table" and next(scope.bosses) ~= nil and type(context.bosses) == "table" then
      local upcoming = false
      for _, encounterID in ipairs(scope.bosses) do
        if context.bosses[encounterID] then upcoming = true; break end
      end
      if not upcoming then return false, "boss" end
    end
  elseif scope.kind == "global" then
    local group = messageGroup(message, context, groups)
    if not group then return false, "group" end
    if group.manual then return false, "manual" end
    -- In the open world, the group you are in counts as its content: a party
    -- shows dungeon groups, a raid group shows raid groups.
    local groupContent = context.contentType == "world" and context.groupContent or nil
    if not includes(group.contentTypes, context.contentType)
      and not (groupContent and includes(group.contentTypes, groupContent)) then
      return false, "group content type"
    end
  else return false, "invalid scope" end
  local filters = type(message.filters) == "table" and message.filters or {}
  -- One option for both; the stored name is from when it covered only keys.
  if filters.hideInMythicPlus == true then
    if context.mythicPlus == true then return false, "mythic+" end
    if context.raidBoss == true then return false, "raid boss" end
  end
  -- filters.me uses the same entries as filters.party, matched against the player.
  if not partyMatches(filters.me, { { classID = context.classID, specID = context.specID, talents = context.talents } }) then return false, "class" end
  -- Pre-entry callouts may still carry separate class/spec lists.
  if not includes(filters.classes, context.classID) then return false, "class" end
  if not includes(filters.specs, context.specID) then return false, "spec" end
  if not includes(filters.roles, context.role) then return false, "role" end
  local partyEntries = type(filters.party) == "table" and filters.party or {}
  if #partyEntries > 0 then
    local player = { classID = context.classID, specID = context.specID, role = context.role, talents = context.talents }
    local matchAll = filters.partyMatch == "all"
    local matched = matchAll
    for _, entry in ipairs(partyEntries) do
      local entryMatches = Filters.partyEntryMatches(entry, context.party, player)
      if matchAll and not entryMatches then matched = false; break end
      if not matchAll and entryMatches then matched = true; break end
    end
    if not matched then return false, "party" end
  end
  return true
end

function Filters.applicable(messages, context, groups)
  local result = {}
  if type(messages) ~= "table" then return result end
  for _, message in ipairs(messages) do
    if type(message) == "table" and Filters.matches(message, context, groups) then result[#result + 1] = message end
  end
  table.sort(result, function(a, b)
    -- This instance's callouts first, then ordered global groups.
    local ag = a.scope.kind == "instance" and 0 or 1
    local bg = b.scope.kind == "instance" and 0 or 1
    if ag ~= bg then return ag < bg end
    if ag == 1 then
      local aGroup = messageGroup(a, context, groups)
      local bGroup = messageGroup(b, context, groups)
      local aOrder = aGroup and aGroup.order or math.huge
      local bOrder = bGroup and bGroup.order or math.huge
      if aOrder ~= bOrder then return aOrder < bOrder end
    end
    local aOrder, bOrder = a.order or 0, b.order or 0
    if aOrder ~= bOrder then return aOrder < bOrder end
    local aLabel, bLabel = tostring(a.label or ""), tostring(b.label or "")
    if aLabel ~= bLabel then return aLabel < bLabel end
    return tostring(a.id or "") < tostring(b.id or "")
  end)
  -- A custom separator only shows between two callouts of its own group:
  -- never first or last in a group, and never two in a row.
  local kept = {}
  for index, message in ipairs(result) do
    if message.kind == "separator" then
      local previous, following = kept[#kept], nil
      for later = index + 1, #result do
        if result[later].kind ~= "separator" then following = result[later]; break end
      end
      if previous and previous.kind ~= "separator" and previous.scope.kind == message.scope.kind
        and following and following.scope.kind == message.scope.kind
        and (message.scope.kind ~= "global" or (groupID(previous, context, groups) == groupID(message, context, groups)
          and groupID(following, context, groups) == groupID(message, context, groups))) then
        kept[#kept + 1] = message
      end
    else
      kept[#kept + 1] = message
    end
  end
  return kept
end

if type(addon) == "table" then addon.Core.Filters = Filters end
return Filters
