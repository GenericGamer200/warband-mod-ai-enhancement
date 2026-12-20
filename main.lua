-- AI Enhancement: Utility AI + GOAP + Behavior Tree + Gang-Up Limiter + O(N) Spatial Grid + Config Menu
-- Portable drop-in build: requires only main.lua + msfiles/header_operations.py + header_triggers.py

local CFG = {
  -- Trigger intervals
  fastTick        = 0.05, -- 20 Hz: BT reflexes (block, kick dodge, GOAP step execution)
  tacticalTick    = 0.20, -- 5 Hz: Gang-up limiter + Utility AI + GOAP replanning

  -- 0. Elite threshold for Utility + GOAP (Feints & Sidestep Dodges)
  eliteMinSkill   = 0.55, -- Heroes/Lords + bots >= this skill get Feints & Sidestep Dodges

  -- 1. Gang-up limiter
  reach           = 3.5,
  cap             = 2,
  searchDist      = 10.0,
  nudgeMs         = 800,

  -- 2. Troop stats -> skill (0.0 .. 1.0) — dynamically auto-calibrated on first battle
  profRef         = 200,
  levelRef        = 40,
  profWeight      = 0.75,

  -- 3. Behavior Tree Defense (block scaling + Kick Avoidance)
  blockReach      = 2.6,
  blockMs         = 400,
  reactChance     = { 0.72, 0.94 },
  reactMs         = { 320, 120 },
  dirAccuracy     = { 0.96, 0.98 },
  jitter          = 0.15,
  kickDodgeDist   = 1.65,
  kickDodgeMs     = 350,

  -- 4. Utility AI & GOAP Offense (Kicks for all tiers; Feints & Sidestep Dodges for elites)
  kickReach       = 1.65,
  kickLockMs      = 550,
  kickCooldownMs  = 2800,
  feintHoldMs     = 190,
  feintCooldownMs = 2200,
  sideDodgeDist   = 130,
  sideDodgeMs     = 350,
  sideDodgeCdMs   = 2600,

  -- 5. Open-field approach steering (breaks conga lines & avoids getting stuck)
  steerEnabled    = true,
  steerMinDist    = 4.5,  -- stop steering and hand off to melee combat within 4.5m
  steerMaxDist    = 35.0, -- only steer while closing distance (< 35m)
  allySepDist     = 2.2,  -- personal space radius (m) to fan out from nearby allies
  unstuckSpeed    = 0.6,  -- m/s threshold to detect a bot stuck on a tree/rock
}

math.randomseed(math.floor(getTime()))

local function clamp01(x)
  if x < 0 then return 0 elseif x > 1 then return 1 end
  return x
end

---------------------------------------------------------------- UNIVERSAL AUTO-DETECT MOD DATA
-- 1. Get active module path directly from Lua's own script file path
local src = debug.getinfo(1, "S").source or ""
local MOD_PATH = src:match("^@?(.-)[/\\]lua[/\\][^/\\]+$") or ""
log_rgl("[AI-ENH] Active module path: " .. (MOD_PATH ~= "" and MOD_PATH or "UNKNOWN"))

-- 2. Load saved player config if present
local USER_CFG_PATH = (MOD_PATH ~= "") and (MOD_PATH .. "/lua/ai_user_cfg.lua") or ""
if USER_CFG_PATH ~= "" then
  local loader = loadfile(USER_CFG_PATH)
  if loader then
    local ok, saved = pcall(loader)
    if ok and type(saved) == "table" then
      for k, v in pairs(saved) do
        if CFG[k] ~= nil then CFG[k] = v end
      end
      log_rgl("[AI-ENH] Loaded saved player config from " .. USER_CFG_PATH)
    end
  end
end

local function saveUserConfig()
  if USER_CFG_PATH == "" then return end
  local f = io.open(USER_CFG_PATH, "w")
  if not f then return end
  f:write("return {\n")
  f:write(string.format("  reactChance = { %.2f, %.2f },\n", CFG.reactChance[1], CFG.reactChance[2]))
  f:write(string.format("  cap = %d,\n", CFG.cap))
  f:write(string.format("  eliteMinSkill = %.2f,\n", CFG.eliteMinSkill))
  f:write(string.format("  kickCooldownMs = %d,\n", CFG.kickCooldownMs))
  f:write(string.format("  feintCooldownMs = %d,\n", CFG.feintCooldownMs))
  f:write(string.format("  sideDodgeCdMs = %d,\n", CFG.sideDodgeCdMs))
  f:write(string.format("  steerEnabled = %s,\n", tostring(CFG.steerEnabled)))
  f:write("}\n")
  f:close()
end

-- 3. Auto-detect kick animation IDs from the active mod's actions.txt
local KICK_ANIMS = {}
if MOD_PATH ~= "" then
  local f = io.open(MOD_PATH .. "/actions.txt", "r")
  if f then
    local idx = -1
    for line in f:lines() do
      local name = line:match("^([%w_]+)%s+%d+%s+%d+")
      if name then
        idx = idx + 1
        if name == "kick_right_leg" or name == "kick_left_leg" then
          KICK_ANIMS[idx] = true
        end
      end
    end
    f:close()
    log_rgl("[AI-ENH] Auto-loaded kick anims from " .. MOD_PATH .. "/actions.txt")
  end
end

-- 4. Universal PBOD / FormAI global variable detector & logger
local hasFormAIMod  = false
local hasPBOD       = false
local hasFormations = false
local formVarIdx    = nil
local formVarName   = "none"
local fallbackVars  = {}

if MOD_PATH ~= "" then
  local f = io.open(MOD_PATH .. "/variables.txt", "r")
  if f then
    local idx = -1
    for line in f:lines() do
      local varName = line:match("^([%w_]+)")
      if varName then
        idx = idx + 1
        local low = varName:lower()
        local isForm = low:find("formation") and not low:find("information")
        local isPbod = low:find("pbod") ~= nil
        if isForm or isPbod then
          hasFormAIMod = true
          if isForm then hasFormations = true end
          if isPbod then hasPBOD = true end
          if low == "g_formation_mode" or low == "formation_mode" or low == "formation_battle_mode" then
            formVarIdx  = idx
            formVarName = varName
          else
            fallbackVars[#fallbackVars + 1] = { idx = idx, name = varName }
          end
          log_rgl(string.format("[AI-ENH] Detected variable: %s (idx=%d)", varName, idx))
        end
      end
    end
    f:close()
  end
end

if not formVarIdx and #fallbackVars > 0 then
  formVarIdx  = fallbackVars[1].idx
  formVarName = fallbackVars[1].name
end

if hasFormAIMod then
  local kind = (hasFormations and hasPBOD) and "FormAI + PBOD"
      or (hasPBOD and "PBOD only" or "FormAI only")
  log_rgl(string.format("[AI-ENH] Framework summary: %s | Toggle var: %s (idx=%s)",
    kind, formVarName, tostring(formVarIdx)))
else
  log_rgl("[AI-ENH] Framework summary: Vanilla/Non-FormAI mod -> Utility + GOAP always enabled")
end

local lastFormState = nil
local function isAgentInFormationMode()
  local enabled = true
  local rawVal  = "N/A"
  if hasFormAIMod and formVarIdx then
    rawVal  = tostring(game.gvar[formVarIdx])
    enabled = (game.gvar[formVarIdx] ~= 0)
  end
  if enabled ~= lastFormState then
    lastFormState = enabled
    log_rgl(string.format("[AI-ENH] Formation Mode State: %s (var %s = %s) -> Utility+GOAP %s",
      enabled and "ENABLED" or "DISABLED", formVarName, rawVal, enabled and "ON" or "OFF"))
  end
  return enabled
end

---------------------------------------------------------------- IN-GAME CONFIG MENU (PAGE DOWN)
local KEY_PGDN   = 0xD1
local KEY_UP     = 0xC8
local KEY_DOWN   = 0xD0
local KEY_LEFT   = 0xCB
local KEY_RIGHT  = 0xCD
local KEY_BACK   = 0x0E
local KEY_ENTER  = 0x1C
local KEY_NUMENT = 0x9C

local DIGIT_KEYS = {
  [0x02] = "1",
  [0x03] = "2",
  [0x04] = "3",
  [0x05] = "4",
  [0x06] = "5",
  [0x07] = "6",
  [0x08] = "7",
  [0x09] = "8",
  [0x0A] = "9",
  [0x0B] = "0",
  [0x4F] = "1",
  [0x50] = "2",
  [0x51] = "3",
  [0x4B] = "4",
  [0x4C] = "5",
  [0x4D] = "6",
  [0x47] = "7",
  [0x48] = "8",
  [0x49] = "9",
  [0x52] = "0",
}

local menuOpen   = false
local menuIdx    = 1
local typeBuf    = ""

local MENU_ITEMS = {
  {
    name    = "Low-Tier Block Rate",
    numeric = true,
    get     = function() return math.floor(CFG.reactChance[1] * 100 + 0.5) .. "%" end,
    step    = function(d) CFG.reactChance[1] = clamp01(CFG.reactChance[1] + d * 0.05) end,
    setNum  = function(n) CFG.reactChance[1] = clamp01(n / 100) end,
  },
  {
    name    = "Elite/Lord Block Rate",
    numeric = true,
    get     = function() return math.floor(CFG.reactChance[2] * 100 + 0.5) .. "%" end,
    step    = function(d) CFG.reactChance[2] = clamp01(CFG.reactChance[2] + d * 0.05) end,
    setNum  = function(n) CFG.reactChance[2] = clamp01(n / 100) end,
  },
  {
    name    = "Max Attackers Per Target (Gang-Up Cap)",
    numeric = true,
    get     = function() return tostring(CFG.cap) end,
    step    = function(d) CFG.cap = math.max(1, math.min(10, CFG.cap + d)) end,
    setNum  = function(n) CFG.cap = math.max(1, math.min(10, math.floor(n))) end,
  },
  {
    name    = "Elite Feint/Dodge Skill Cutoff",
    numeric = true,
    get     = function() return math.floor(CFG.eliteMinSkill * 100 + 0.5) .. "%" end,
    step    = function(d) CFG.eliteMinSkill = clamp01(CFG.eliteMinSkill + d * 0.05) end,
    setNum  = function(n) CFG.eliteMinSkill = clamp01(n / 100) end,
  },
  {
    name = "Bot Kicks (All Tiers)",
    get  = function() return (CFG.kickCooldownMs < 90000) and "ON" or "OFF" end,
    step = function() CFG.kickCooldownMs = (CFG.kickCooldownMs < 90000) and 999999 or 2800 end,
  },
  {
    name = "Bot Feints (Elites)",
    get  = function() return (CFG.feintCooldownMs < 90000) and "ON" or "OFF" end,
    step = function() CFG.feintCooldownMs = (CFG.feintCooldownMs < 90000) and 999999 or 2200 end,
  },
  {
    name = "Bot Sidestep Dodges (Elites)",
    get  = function() return (CFG.sideDodgeCdMs < 90000) and "ON" or "OFF" end,
    step = function() CFG.sideDodgeCdMs = (CFG.sideDodgeCdMs < 90000) and 999999 or 2600 end,
  },
  {
    name = "Field Line-Spread & Unstuck Steering",
    get  = function() return CFG.steerEnabled and "ON" or "OFF" end,
    step = function() CFG.steerEnabled = not CFG.steerEnabled end,
  },
}

local function commitTypedValue()
  if typeBuf ~= "" then
    local val = tonumber(typeBuf)
    local item = MENU_ITEMS[menuIdx]
    if val and item.setNum then
      item.setNum(val)
    end
    typeBuf = ""
  end
end

local function renderMenu()
  game.display_message("=== AI ENHANCEMENT CONFIG (Up/Down: Select | Left/Right or 0-9 + Enter: Edit | PgDn: Save) ===",
    0xFFDD55)
  for i, item in ipairs(MENU_ITEMS) do
    local prefix = (i == menuIdx) and ">> " or "    "
    local color  = (i == menuIdx) and 0x55FF55 or 0xCCCCCC
    local valStr = (i == menuIdx and typeBuf ~= "") and ("Typing: " .. typeBuf .. "_") or item.get()
    game.display_message(string.format("%s%s: [%s]", prefix, item.name, valStr), color)
  end
end

local function pollConfigMenu()
  if game.key_clicked(KEY_PGDN) then
    commitTypedValue()
    menuOpen = not menuOpen
    if menuOpen then
      renderMenu()
    else
      saveUserConfig()
      game.display_message("[AI Enhancement] Settings saved to ai_user_cfg.lua!", 0x55FF55)
    end
    return
  end
  if not menuOpen then return end
  local item = MENU_ITEMS[menuIdx]
  if item.numeric then
    for scan, digit in pairs(DIGIT_KEYS) do
      if game.key_clicked(scan) and #typeBuf < 3 then
        typeBuf = typeBuf .. digit
        renderMenu()
        return
      end
    end
    if typeBuf ~= "" and game.key_clicked(KEY_BACK) then
      typeBuf = typeBuf:sub(1, -2)
      renderMenu()
      return
    end
    if typeBuf ~= "" and (game.key_clicked(KEY_ENTER) or game.key_clicked(KEY_NUMENT)) then
      commitTypedValue()
      renderMenu()
      return
    end
  end
  if game.key_clicked(KEY_UP) then
    commitTypedValue()
    menuIdx = (menuIdx <= 1) and #MENU_ITEMS or (menuIdx - 1)
    renderMenu()
  elseif game.key_clicked(KEY_DOWN) then
    commitTypedValue()
    menuIdx = (menuIdx >= #MENU_ITEMS) and 1 or (menuIdx + 1)
    renderMenu()
  elseif game.key_clicked(KEY_LEFT) then
    typeBuf = ""
    item.step(-1)
    renderMenu()
  elseif game.key_clicked(KEY_RIGHT) then
    typeBuf = ""
    item.step(1)
    renderMenu()
  end
end
---------------------------------------------------------------- DYNAMIC STAT AUTO-CALIBRATOR
local calibrated = false
local skillCache, heroCache = {}, {}
local function autoCalibrateStats(aliveAgents)
  if calibrated or #aliveAgents < 4 then return end
  local maxProf, maxLvl = 180, 35
  for _, a in ipairs(aliveAgents) do
    local troop = game.agent_get_troop_id(0, a)
    if not game.troop_is_hero(troop) then
      local p1 = game.store_proficiency_level(0, troop, 0) or 0
      local p2 = game.store_proficiency_level(0, troop, 1) or 0
      local p3 = game.store_proficiency_level(0, troop, 2) or 0
      local lvl = game.store_character_level(0, troop) or 1
      local topP = math.max(p1, p2, p3)
      if topP > maxProf then maxProf = topP end
      if lvl > maxLvl then maxLvl = lvl end
    end
  end
  CFG.profRef           = math.max(200, math.floor(maxProf * 0.90))
  CFG.levelRef          = math.max(40, math.floor(maxLvl * 0.95))
  skillCache, heroCache = {}, {}
  calibrated            = true
  log_rgl(string.format("[AI-ENH] Auto-calibrated stats for mod -> profRef=%d, levelRef=%d", CFG.profRef, CFG.levelRef))
end
---------------------------------------------------------------- HELPERS & O(N) SPATIAL GRID
local function lerp(pair, s) return pair[1] + (pair[2] - pair[1]) * s end
local function mirrorLR(d)
  if d == 1 then return 2 elseif d == 2 then return 1 end
  return d
end
local function otherDir(d)
  local r = math.random(0, 2)
  local c = 0
  for k = 0, 3 do
    if k ~= d then
      if c == r then return k end
      c = c + 1
    end
  end
  return d
end
local CELL_SIZE = 10.0
local function buildSpatialGrid(alive, pos)
  local grid = {}
  for _, a in ipairs(alive) do
    local cx = math.floor(pos[a][1] / CELL_SIZE)
    local cy = math.floor(pos[a][2] / CELL_SIZE)
    local row = grid[cx]
    if not row then
      row = {}
      grid[cx] = row
    end
    local cell = row[cy]
    if not cell then
      cell = {}
      row[cy] = cell
    end
    cell[#cell + 1] = a
  end
  return grid
end
local function forEachNearby(grid, x, y, fn)
  local cx = math.floor(x / CELL_SIZE)
  local cy = math.floor(y / CELL_SIZE)
  for ix = cx - 1, cx + 1 do
    local row = grid[ix]
    if row then
      for iy = cy - 1, cy + 1 do
        local cell = row[iy]
        if cell then
          for i = 1, #cell do
            fn(cell[i])
          end
        end
      end
    end
  end
end
local function getSkill(agent)
  local troop = game.agent_get_troop_id(0, agent)
  local s = skillCache[troop]
  if s then return s, heroCache[troop] end
  local isHero = game.troop_is_hero(troop)
  if isHero then
    s = 0.85
  else
    local p1 = game.store_proficiency_level(0, troop, 0) or 0
    local p2 = game.store_proficiency_level(0, troop, 1) or 0
    local p3 = game.store_proficiency_level(0, troop, 2) or 0
    local lvl = game.store_character_level(0, troop) or 1
    local prof = math.max(p1, p2, p3)
    s = clamp01(CFG.profWeight * clamp01(prof / CFG.profRef) + (1 - CFG.profWeight) * clamp01(lvl / CFG.levelRef))
  end
  skillCache[troop] = s
  heroCache[troop] = isHero
  return s, isHero
end
local function isKicking(agent)
  local anim0 = game.agent_get_animation(0, agent, 0)
  return (anim0 and KICK_ANIMS[anim0]) or false
end
local function getDist(a, b)
  game.agent_get_position(1, a)
  game.agent_get_position(2, b)
  local p1, p2 = game.preg[1].o, game.preg[2].o
  local dx = p2.x - p1.x
  local dy = p2.y - p1.y
  return math.sqrt(dx * dx + dy * dy)
end
local function isFootBot(a)
  return game.agent_is_human(a) and game.agent_is_alive(a)
      and game.agent_is_non_player(a) and (game.agent_get_horse(0, a) or -1) < 0
end
---------------------------------------------------------------- STATE TABLES
local nudging    = {}
local dodges     = {}
local pendingBlk = {}
local blockStart = {}
local goapState  = {}
local function getGoap(a)
  local st = goapState[a]
  if not st then
    st = { goal = "PressAttack", plan = {}, cdKick = 0, cdFeint = 0, cdDodge = 0 }
    goapState[a] = st
  end
  return st
end
---------------------------------------------------------------- OPEN-FIELD STEERING (O(N) SPATIAL GRID)
local steering       = {} -- [agent] = expire_ms
local stuckSide      = {} -- [agent] = 1 (right) or -1 (left)
local fieldTmplCache = {}
local function checkFieldMission(tmpl)
  if not tmpl or tmpl < 0 then return false end
  if fieldTmplCache[tmpl] ~= nil then return fieldTmplCache[tmpl] end
  local isField = false
  if MOD_PATH ~= "" then
    local f = io.open(MOD_PATH .. "/mission_templates.txt", "r")
    if f then
      local idx = -1
      for line in f:lines() do
        local name = line:match("^mst_([%w_]+)")
        if name then
          idx = idx + 1
          if idx == tmpl then
            isField = (name == "lead_charge" or name == "quick_battle_battle")
            break
          end
        end
      end
      f:close()
    end
  end
  fieldTmplCache[tmpl] = isField
  return isField
end
local function updateFieldSteering(tmpl, alive, pos, team, grid, now)
  if not CFG.steerEnabled or not checkFieldMission(tmpl) then return end
  -- 1. Release bots that arrived in melee range, expired, or died
  for a, exp in pairs(steering) do
    local t = pos[a] and game.agent_ai_get_look_target(0, a) or -1
    local d = (t >= 0 and pos[t]) and math.sqrt((pos[a][1] - pos[t][1]) ^ 2 + (pos[a][2] - pos[t][2]) ^ 2) or 0
    if not pos[a] or d <= CFG.steerMinDist or now >= exp then
      if pos[a] and not nudging[a] and not dodges[a] then
        game.agent_clear_scripted_mode(a)
        game.agent_force_rethink(a)
      end
      steering[a] = nil
    end
  end
  -- 2. Apply lateral line-spread & unstuck steering during approach (4.5m .. 35m)
  for _, a in ipairs(alive) do
    if game.agent_is_non_player(a) and not nudging[a] and not dodges[a] then
      local t = game.agent_ai_get_look_target(0, a)
      if t and t >= 0 and pos[t] and team[t] ~= team[a] then
        local ax, ay = pos[a][1], pos[a][2]
        local dx, dy = pos[t][1] - ax, pos[t][2] - ay
        local d = math.sqrt(dx * dx + dy * dy)
        if d > CFG.steerMinDist and d < CFG.steerMaxDist then
          local ux, uy = dx / d, dy / d
          local rx, ry = uy, -ux
          -- A. Friendly separation force via O(1) spatial grid lookup
          local sepX, sepY, neighbors = 0, 0, 0
          forEachNearby(grid, ax, ay, function(other)
            if other ~= a and team[other] == team[a] then
              local adx, ady = ax - pos[other][1], ay - pos[other][2]
              local ad = math.sqrt(adx * adx + ady * ady)
              if ad > 0.05 and ad < CFG.allySepDist then
                local weight = (CFG.allySepDist - ad) / CFG.allySepDist
                sepX = sepX + (adx / ad) * weight
                sepY = sepY + (ady / ad) * weight
                neighbors = neighbors + 1
              end
            end
          end)
          -- B. Unstuck feeler (checks if bot is snagging on a tree/rock while advancing)
          game.agent_get_speed(1, a)
          local spd = math.sqrt((game.preg[1].o.x) ^ 2 + (game.preg[1].o.y) ^ 2)
          local sidestep = 0
          if spd < CFG.unstuckSpeed then
            stuckSide[a] = stuckSide[a] or ((a % 2 == 0) and 1 or -1)
            sidestep = stuckSide[a] * 3.0
          else
            stuckSide[a] = nil
          end
          if neighbors > 0 or sidestep ~= 0 then
            local wx = ax + ux * 5.0 + sepX * 2.5 + rx * sidestep
            local wy = ay + uy * 5.0 + sepY * 2.5 + ry * sidestep
            game.init_position(2)
            game.preg[2].o.x = wx
            game.preg[2].o.y = wy
            game.agent_set_scripted_destination(a, 2, 1, 0)
            steering[a] = now + 450
          end
        end
      end
    end
  end
end
---------------------------------------------------------------- UTILITY AI & GOAP PLANNER
local function evaluateUtilityAndPlan(a, target, dist, nearbyEnemies, now)
  local st = getGoap(a)
  if #st.plan > 0 then return end
  local sk, isHero = getSkill(a)
  local isElite = isHero or (sk >= CFG.eliteMinSkill)
  local hp = (game.store_agent_hit_points(0, a, 0) or 100) / 100.0
  local dmgTaken = clamp01(1.0 - hp)
  local targetDef = game.agent_get_defend_action(0, target)
  local turtleSec = 0
  if targetDef ~= 0 and blockStart[target] then
    turtleSec = (now - blockStart[target]) / 1000.0
  end
  -- Available to ALL tiers: kick blocking opponents
  local uBreakTurtle = 0
  if targetDef ~= 0 and dist <= CFG.kickReach and now >= st.cdKick then
    local tNorm = clamp01(turtleSec / 0.8)
    uBreakTurtle = (0.65 + 0.35 * (tNorm * tNorm)) * (0.55 + 0.45 * sk)
  end
  -- Elite-only: tactical sidestep dodge & feints
  local uEvade = 0
  if isElite and now >= st.cdDodge and dist <= 2.4 then
    local outnum = clamp01((nearbyEnemies - 1) * 0.45)
    uEvade = clamp01((dmgTaken * dmgTaken) * 0.8 + outnum * 0.75)
  end
  local uBait = 0
  if isElite and targetDef == 0 and now >= st.cdFeint and dist >= 1.25 and dist <= 2.35 and game.agent_get_attack_action(0, target) == 0 then
    uBait = 0.55 * sk
  end
  local uPress = 0.45
  local bestGoal, bestScore = "PressAttack", uPress
  if uBreakTurtle > bestScore then bestGoal, bestScore = "BreakTurtle", uBreakTurtle end
  if uEvade > bestScore then bestGoal, bestScore = "EvadeAndReposition", uEvade end
  if uBait > bestScore then bestGoal, bestScore = "BaitAndCounter", uBait end
  st.goal = bestGoal
  if bestGoal == "BreakTurtle" then
    local slashDir = (math.random() < 0.5) and 1 or 2
    st.plan = {
      { act = "Kick" },
      { act = "KickLock", untilMs = now + CFG.kickLockMs },
      { act = "Slash",    dir = slashDir },
    }
    st.cdKick = now + CFG.kickCooldownMs
  elseif bestGoal == "BaitAndCounter" then
    local slashDir = (math.random() < 0.5) and 1 or 2
    st.plan = {
      { act = "FeintReady", untilMs = now + CFG.feintHoldMs },
      { act = "FeintSlash", dir = slashDir },
    }
    st.cdFeint = now + CFG.feintCooldownMs
  elseif bestGoal == "EvadeAndReposition" then
    local side = (math.random() < 0.5) and CFG.sideDodgeDist or -CFG.sideDodgeDist
    st.plan = {
      { act = "SideDodge", side = side,            untilMs = now + CFG.sideDodgeMs },
      { act = "Guard",     dir = math.random(0, 3) },
    }
    st.cdDodge = now + CFG.sideDodgeCdMs
  end
end
---------------------------------------------------------------- BEHAVIOR TREE (FAST TICK 0.05s)
local function onFastTick()
  local now = getTime()
  pollConfigMenu()
  for a, expire in pairs(dodges) do
    if not game.agent_is_alive(a) or now >= expire then
      if game.agent_is_alive(a) and not nudging[a] then
        game.agent_clear_scripted_mode(a)
        game.agent_force_rethink(a)
      end
      dodges[a] = nil
    end
  end
  for a in game.agentsIt() do
    if game.agent_is_human(a) and game.agent_is_alive(a) and (game.agent_get_horse(0, a) or -1) < 0 then
      local atk = game.agent_get_attack_action(0, a)
      local defAct = game.agent_get_defend_action(0, a)
      if defAct ~= 0 then
        if not blockStart[a] then blockStart[a] = now end
      else
        blockStart[a] = nil
      end
      local e = pendingBlk[a]
      if e and (atk == 0 or atk == 3 or atk == 4 or (now - e.t0 > 2500)) then
        pendingBlk[a] = nil
        e = nil
      end
      -- BT Branch 1: Reactive Directional Block
      local stA = goapState[a]
      local aLocked = stA and stA.plan[1] and stA.plan[1].act == "KickLock"
      if not e and (atk == 1 or atk == 2) and not aLocked then
        local def = game.agent_ai_get_look_target(0, a)
        local stD = def and goapState[def]
        local dLocked = stD and stD.plan[1] and stD.plan[1].act == "KickLock"
        if def and def >= 0 and isFootBot(def) and not nudging[def] and not dodges[def] and not dLocked then
          if game.agent_get_team(0, a) ~= game.agent_get_team(0, def) then
            local dir = game.agent_get_action_dir(0, a)
            local dist = getDist(def, a)
            if dir >= 0 and dir <= 3 and dist <= CFG.blockReach then
              local sk = getSkill(def)
              if math.random() < lerp(CFG.reactChance, sk) then
                local hasShield = (game.agent_get_wielded_item(0, def, 1) or -1) >= 0
                local idealDir = hasShield and dir or mirrorLR(dir)
                local chosenDir = (math.random() < lerp(CFG.dirAccuracy, sk)) and idealDir or otherDir(idealDir)
                local delay = lerp(CFG.reactMs, sk) * (1 + (math.random() * 2 - 1) * CFG.jitter)
                pendingBlk[a] = { def = def, t0 = now, due = now + delay, cmd = chosenDir, done = false }
              else
                pendingBlk[a] = { def = def, t0 = now, due = now + 9999, done = true }
              end
            end
          end
        end
      elseif e and not e.done and now >= e.due then
        e.done = true
        local d = e.def
        if isFootBot(d) and not dodges[d] and game.agent_get_attack_action(0, d) == 0 then
          game.agent_set_defend_action(d, e.cmd, CFG.blockMs)
        end
      end
      -- BT Branch 2: Kick Avoidance & GOAP Plan Execution
      if game.agent_is_non_player(a) and not nudging[a] then
        local target = game.agent_ai_get_look_target(0, a)
        if target and target >= 0 and game.agent_is_human(target) and game.agent_is_alive(target) then
          if game.agent_get_team(0, a) ~= game.agent_get_team(0, target) then
            local sk = getSkill(a)
            local dist = getDist(a, target)
            if dist <= CFG.kickDodgeDist and isKicking(target) and not dodges[a] then
              if math.random() < (0.35 + 0.65 * sk) then
                if stA then stA.plan = {} end
                game.agent_get_position(3, a)
                local side = (math.random() < 0.5) and 50 or -50
                game.position_move_x(3, side)
                game.position_move_y(3, -140)
                game.agent_set_scripted_destination(a, 3, 1, 0)
                dodges[a] = now + CFG.kickDodgeMs
              end
            elseif stA and #stA.plan > 0 then
              local step = stA.plan[1]
              if step.act == "Kick" then
                if dist <= CFG.kickReach and atk ~= 2 and atk ~= 3 then
                  game.agent_set_defend_action(a, -2, 0)
                  game.agent_set_attack_action(a, -2, 0)
                  game.agent_kick(a)
                end
                table.remove(stA.plan, 1)
              elseif step.act == "KickLock" then
                if now < step.untilMs then
                  game.agent_set_attack_action(a, -2, 0)
                else
                  table.remove(stA.plan, 1)
                end
              elseif step.act == "Slash" then
                game.agent_set_attack_action(a, step.dir, 0)
                table.remove(stA.plan, 1)
              elseif step.act == "FeintReady" then
                if now < step.untilMs then
                  game.agent_set_attack_action(a, 3, 1)
                else
                  game.agent_set_attack_action(a, -2, 0)
                  table.remove(stA.plan, 1)
                end
              elseif step.act == "FeintSlash" then
                game.agent_set_attack_action(a, step.dir, 0)
                table.remove(stA.plan, 1)
              elseif step.act == "SideDodge" then
                if not dodges[a] then
                  game.agent_get_position(3, a)
                  game.position_move_x(3, step.side)
                  game.position_move_y(3, -40)
                  game.agent_set_scripted_destination(a, 3, 1, 0)
                  dodges[a] = step.untilMs
                end
                table.remove(stA.plan, 1)
              elseif step.act == "Guard" then
                game.agent_set_defend_action(a, step.dir, 400)
                table.remove(stA.plan, 1)
              end
            end
          end
        end
      end
    end
  end
  return true
end
---------------------------------------------------------------- TACTICAL TICK (0.20s): O(N) CROWD + STEER + GOAP
local function onTacticalTick(tmpl)
  local now = getTime()
  local pos, team, alive = {}, {}, {}
  for a in game.agentsIt() do
    if game.agent_is_human(a) and game.agent_is_alive(a) and (game.agent_get_horse(0, a) or -1) < 0 then
      game.agent_get_position(1, a)
      local o = game.preg[1].o
      pos[a] = { o.x, o.y }
      team[a] = game.agent_get_team(0, a)
      alive[#alive + 1] = a
    end
  end
  if #alive == 0 then return true end
  if not calibrated then autoCalibrateStats(alive) end
  -- Build O(N) 10m x 10m spatial hash grid once per tick
  local grid = buildSpatialGrid(alive, pos)
  updateFieldSteering(tmpl, alive, pos, team, grid, now)
  local function dist(a, b)
    local dx, dy = pos[a][1] - pos[b][1], pos[a][2] - pos[b][2]
    return math.sqrt(dx * dx + dy * dy)
  end
  local attackersOn = {}
  local enemiesNear = {}
  for _, a in ipairs(alive) do
    local t = game.agent_ai_get_look_target(0, a)
    if t and t >= 0 and pos[t] and team[t] ~= team[a] then
      local d = dist(a, t)
      if d <= CFG.reach then
        attackersOn[t] = attackersOn[t] or {}
        attackersOn[t][#attackersOn[t] + 1] = { a = a, d = d }
        enemiesNear[t] = (enemiesNear[t] or 0) + 1
      end
    end
  end
  for a, info in pairs(nudging) do
    local t = info.target
    if not pos[a] or not pos[t] or dist(a, t) <= 2.2 or now >= info.expire then
      if pos[a] then
        game.agent_clear_scripted_mode(a)
        game.agent_force_rethink(a)
      end
      nudging[a] = nil
    else
      game.agent_get_position(2, t)
      game.agent_set_scripted_destination(a, 2, 1, 0)
    end
  end
  -- Gang-up target reassignment via O(1) spatial grid lookup
  for t, list in pairs(attackersOn) do
    if #list > CFG.cap then
      table.sort(list, function(x, y) return x.d > y.d end)
      for i = CFG.cap + 1, #list do
        local a = list[i].a
        if not nudging[a] and not dodges[a] and game.agent_is_non_player(a) and game.agent_get_attack_action(0, a) == 0 then
          local bestTarget, bestDist = nil, CFG.searchDist
          forEachNearby(grid, pos[a][1], pos[a][2], function(candidate)
            if team[candidate] ~= team[a] and candidate ~= t then
              local count = attackersOn[candidate] and #attackersOn[candidate] or 0
              if count < CFG.cap then
                local d = dist(a, candidate)
                if d < bestDist then
                  bestTarget, bestDist = candidate, d
                end
              end
            end
          end)
          if bestTarget then
            game.agent_get_position(2, bestTarget)
            game.agent_set_scripted_destination(a, 2, 1, 0)
            nudging[a] = { target = bestTarget, expire = now + CFG.nudgeMs }
            attackersOn[bestTarget] = attackersOn[bestTarget] or {}
            attackersOn[bestTarget][#attackersOn[bestTarget] + 1] = { a = a, d = bestDist }
          end
        end
      end
    end
  end
  -- All tiers evaluate kicks; elites additionally evaluate feints & sidestep dodges
  if isAgentInFormationMode() then
    for _, a in ipairs(alive) do
      if game.agent_is_non_player(a) and not nudging[a] and not dodges[a] then
        local t = game.agent_ai_get_look_target(0, a)
        if t and t >= 0 and pos[t] and team[t] ~= team[a] then
          local d = dist(a, t)
          if d <= 2.6 then
            evaluateUtilityAndPlan(a, t, d, enemiesNear[a] or 1, now)
          end
        end
      end
    end
  end
  return true
end
---------------------------------------------------------------- REGISTER TRIGGERS
for i = 0, game.getNumTemplates() - 1 do
  game.addTrigger(i, CFG.fastTick, 0, 0, onFastTick)
  game.addTrigger(i, CFG.tacticalTick, 0, 0, function() return onTacticalTick(i) end)
end
game.display_message("AI Enhancement: Active (Press Page Down in battle for Config)")
