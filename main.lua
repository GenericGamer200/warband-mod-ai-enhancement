-- AI Enhancement: Utility AI + GOAP + Behavior Tree + Gang-Up Limiter + Universal Auto-Detection
-- Portable drop-in build: requires only main.lua + msfiles/header_operations.py + header_triggers.py

local CFG = {
  -- Trigger intervals
  fastTick        = 0.05, -- 20 Hz: BT reflexes (block, kick dodge, GOAP step execution)
  tacticalTick    = 0.20, -- 5 Hz: Gang-up limiter + Utility AI + GOAP replanning

  -- 0. Elite threshold for Utility + GOAP
  eliteMinSkill   = 0.55, -- Heroes/Lords + bots >= this skill get full Utility + GOAP brain

  -- 1. Gang-up limiter
  reach           = 3.5,
  cap             = 2,
  searchDist      = 10.0,
  nudgeMs         = 800,

  -- 2. Troop stats -> skill (0.0 .. 1.0) — dynamically auto-calibrated on first battle
  profRef         = 200,
  levelRef        = 40,
  profWeight      = 0.75,

  -- 3. Behavior Tree Defense (Block & Kick Avoidance)
  blockReach      = 2.6,
  blockMs         = 500,
  reactChance     = { 0.55, 1.00 },
  reactMs         = { 550, 140 },
  dirAccuracy     = { 0.45, 0.97 },
  jitter          = 0.20,
  kickDodgeDist   = 1.65,
  kickDodgeMs     = 350,

  -- 4. Utility AI & GOAP Offense (Kicks, Feints, Sidestep Dodges)
  kickReach       = 1.55,
  kickLockMs      = 550,
  kickCooldownMs  = 2800,
  feintHoldMs     = 190,
  feintCooldownMs = 2200,
  sideDodgeDist   = 130,
  sideDodgeMs     = 350,
  sideDodgeCdMs   = 2600,
}

math.randomseed(math.floor(getTime()))

---------------------------------------------------------------- UNIVERSAL AUTO-DETECT MOD DATA
-- 1. Get active module folder name directly from WSE2 engine (sreg[0])
local MOD_NAME = ""
local ok, res = pcall(function()
  game.get_module_name(0)
  return game.sreg[0]
end)
if ok and type(res) == "string" and res ~= "" then
  MOD_NAME = res
end

local MOD_PATH = (MOD_NAME ~= "") and ("Modules/" .. MOD_NAME) or ""
log_rgl("[AI-ENH] Active module path: " .. (MOD_PATH ~= "" and MOD_PATH or "UNKNOWN"))

-- 2. Auto-detect kick animation IDs from the active mod's actions.txt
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

-- 3. Universal PBOD / FormAI global variable detector & logger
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

-- Log summary of FormAI / PBOD framework detection
if hasFormAIMod then
  local kind = (hasFormations and hasPBOD) and "FormAI + PBOD"
      or (hasPBOD and "PBOD only" or "FormAI only")
  log_rgl(string.format("[AI-ENH] Framework summary: %s | Toggle var: %s (idx=%s)",
    kind, formVarName, tostring(formVarIdx)))
else
  log_rgl("[AI-ENH] Framework summary: Vanilla/Non-FormAI mod -> Utility + GOAP always enabled")
end

-- Track & log whenever formation mode toggles between Enabled and Disabled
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

-- Track & log enemy AI bot formations strictly when state changes
local FORM_NAMES = {
  [0] = "None/Loose",
  [1] = "Ranks",
  [2] = "Shieldwall",
  [3] = "Wedge",
  [4] = "Square",
  [5] = "Off",
}
local lastEnemyState = {} -- ["team_div"] = "formId_stance"

local function logBotFormations(aliveAgents)
  local enemyDivs = {}
  local playerAgent = game.get_player_agent_no(0) or -1
  local playerTeam = (playerAgent >= 0) and game.agent_get_team(0, playerAgent) or 0

  for _, a in ipairs(aliveAgents) do
    local team = game.agent_get_team(0, a)
    local div  = game.agent_get_division(0, a)
    if team >= 0 and team ~= playerTeam and div >= 0 and div <= 8 then
      local key = team .. "_" .. div
      enemyDivs[key] = enemyDivs[key] or { team = team, div = div, count = 0 }
      enemyDivs[key].count = enemyDivs[key].count + 1
    end
  end

  for key, info in pairs(enemyDivs) do
    local fSlot  = game.team_get_slot(0, info.team, 10 + info.div) or 0
    local ord    = game.team_get_movement_order(0, info.team, info.div) or 0
    local stance = (ord == 0) and "Charge" or "Formation/Hold"
    local sig    = tostring(fSlot) .. "_" .. stance

    if lastEnemyState[key] ~= sig then
      lastEnemyState[key] = sig
      local fName = FORM_NAMES[fSlot] or ("Slot10+=" .. tostring(fSlot))
      log_rgl(string.format("[AI-ENH] Enemy AI State Change -> Team %d Div %d (%d troops): Formation=[%s] | Stance=[%s]",
        info.team, info.div, info.count, fName, stance))
    end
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

---------------------------------------------------------------- HELPERS & STATS
local function lerp(pair, s) return pair[1] + (pair[2] - pair[1]) * s end
local function clamp01(x)
  if x < 0 then return 0 elseif x > 1 then return 1 end
  return x
end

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

---------------------------------------------------------------- UTILITY AI & GOAP PLANNER
local function evaluateUtilityAndPlan(a, target, dist, nearbyEnemies, now)
  local st = getGoap(a)
  if #st.plan > 0 then return end

  local sk = getSkill(a)
  local hp = (game.store_agent_hit_points(0, a, 0) or 100) / 100.0
  local dmgTaken = clamp01(1.0 - hp)
  local targetDef = game.agent_get_defend_action(0, target)
  local turtleSec = 0
  if targetDef ~= 0 and blockStart[target] then
    turtleSec = (now - blockStart[target]) / 1000.0
  end
  local uBreakTurtle = 0
  if targetDef ~= 0 and dist <= CFG.kickReach and now >= st.cdKick then
    local tNorm = clamp01(turtleSec / 1.2)
    uBreakTurtle = (0.35 + 0.65 * (tNorm * tNorm)) * (0.6 + 0.4 * sk)
  end
  local uEvade = 0
  if now >= st.cdDodge and dist <= 2.4 then
    local outnum = clamp01((nearbyEnemies - 1) * 0.45)
    uEvade = clamp01((dmgTaken * dmgTaken) * 0.8 + outnum * 0.75)
  end
  local uBait = 0
  if now >= st.cdFeint and dist >= 1.25 and dist <= 2.35 and game.agent_get_attack_action(0, target) == 0 then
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
                if atk == 0 and dist <= CFG.kickReach then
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
---------------------------------------------------------------- TACTICAL TICK (0.20s): CROWD + UTILITY/GOAP
local function onTacticalTick()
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
  if #alive == 0 then
    lastEnemyState = {} -- reset state tracker outside battle
    return true
  end
  if not calibrated then autoCalibrateStats(alive) end
  logBotFormations(alive)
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
  for t, list in pairs(attackersOn) do
    if #list > CFG.cap then
      table.sort(list, function(x, y) return x.d > y.d end)
      for i = CFG.cap + 1, #list do
        local a = list[i].a
        if not nudging[a] and not dodges[a] and game.agent_is_non_player(a) and game.agent_get_attack_action(0, a) == 0 then
          local bestTarget, bestDist = nil, CFG.searchDist
          for _, candidate in ipairs(alive) do
            if team[candidate] ~= team[a] and candidate ~= t then
              local count = attackersOn[candidate] and #attackersOn[candidate] or 0
              if count < CFG.cap then
                local d = dist(a, candidate)
                if d < bestDist then
                  bestTarget, bestDist = candidate, d
                end
              end
            end
          end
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
  if isAgentInFormationMode() then
    for _, a in ipairs(alive) do
      if game.agent_is_non_player(a) and not nudging[a] and not dodges[a] then
        local sk, isHero = getSkill(a)
        if isHero or sk >= CFG.eliteMinSkill then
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
  end
  return true
end
---------------------------------------------------------------- REGISTER TRIGGERS
for i = 0, game.getNumTemplates() - 1 do
  game.addTrigger(i, CFG.fastTick, 0, 0, onFastTick)
  game.addTrigger(i, CFG.tacticalTick, 0, 0, onTacticalTick)
end
game.display_message("AI Enhancement: Universal Auto PBOD/FormAI + Utility + GOAP + BT Active")
