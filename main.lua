-- main.lua
-- AI Enhancement: Utility AI + Action Sequences + Behavior Tree + Gang-Up Limiter
--                 + O(N) Spatial Grid + Anti-Standoff Watchdog
-- Standalone build for WSE2 (no msfiles or gui.lua required)

---------------------------------------------------------------- WSE2 SAFETY SHIMS
if type(game) == "table" and type(game.agentsIt) == "function" then
  local orig_agentsIt = game.agentsIt
  game.agentsIt = function(a, b, c)
    if a == nil or type(a) == "boolean" then
      return orig_agentsIt()
    end
    if b == nil then return orig_agentsIt(a) end
    if c == nil then return orig_agentsIt(a, b) end
    return orig_agentsIt(a, b, c)
  end
end

local function safeLog(msg)
  if type(log_rgl) == "function" then
    pcall(log_rgl, tostring(msg))
  else
    print(tostring(msg))
  end
end

-- Extract numeric agent ID from WSE2 Agent userdata or number
local function getAgentId(ag)
  if type(ag) == "number" then return ag end
  if ag ~= nil then
    if type(ag.getId) == "function" then return ag:getId() end
    if type(ag.id) == "number" then return ag.id end
    if type(ag.no) == "number" then return ag.no end
  end
  return nil
end

-- Safe human check (handles both WSE2 Agent userdata and numeric agent IDs)
local function isHuman(a, ag)
  if type(ag) ~= "number" and ag ~= nil and type(ag.isHuman) == "function" then
    return ag:isHuman() == true
  end
  if type(game) == "table" and type(game.agent_is_human) == "function" then
    local ok, res = pcall(game.agent_is_human, a)
    if ok then return res == true or res == 1 end
  end
  -- Fallback: check troop ID (1-arg or 2-arg WSE2 signature)
  if type(game) == "table" and type(game.agent_get_troop_id) == "function" then
    local ok1, tid1 = pcall(game.agent_get_troop_id, a)
    if ok1 and type(tid1) == "number" and tid1 >= 0 then return true end
    local ok2, tid2 = pcall(game.agent_get_troop_id, 0, a)
    if ok2 and type(tid2) == "number" and tid2 >= 0 then return true end
  end
  return false
end

-- Safe alive check (handles both WSE2 Agent userdata and numeric agent IDs)
local function isAlive(a, ag)
  if type(ag) ~= "number" and ag ~= nil and type(ag.isAlive) == "function" then
    return ag:isAlive() == true
  end
  if type(game) == "table" and type(game.agent_is_alive) == "function" then
    local ok, res = pcall(game.agent_is_alive, a)
    if ok then return res == true or res == 1 end
  end
  -- Fallback: check hit points
  if type(game) == "table" and type(game.store_agent_hit_points) == "function" then
    local ok, hp = pcall(game.store_agent_hit_points, 0, a, 0)
    if ok and type(hp) == "number" then return hp > 0 end
  end
  return false
end

---------------------------------------------------------------- CONFIG (EDIT HERE)
local CFG = {
  enabled             = true,
  debug_messages      = false, -- Verbose logs only (API scan, probe, steer samples)
  diagIntervalMs      = 5000,  -- Stats interval when debug_messages = true
  telemetryIntervalMs = 15000, -- Clean stats interval even when debug_messages = false

  fastTick            = 0.05,  -- 20 Hz: BT reflexes (block, kick dodge, action-sequence execution)
  tacticalTick        = 0.20,  -- 5 Hz: Gang-up limiter + Utility AI + steering + standoff watchdog

  eliteMinSkill       = 0.40,

  -- Gang-up limiter
  reach               = 3.5,
  cap                 = 3,
  searchDist          = 5.5,
  nudgeMs             = 450,

  profRef             = 200,
  levelRef            = 40,
  profWeight          = 0.75,

  blockReach          = 2.6,
  blockMs             = 400,
  reactChance         = { 0.80, 0.97 },
  reactMs             = { 260, 100 },
  dirAccuracy         = { 0.96, 0.98 },
  jitter              = 0.15,
  kickDodgeDist       = 1.65,
  kickDodgeMs         = 220,
  kickDodgeCdMs       = 2400,

  enableKick          = true,
  enableFeint         = true,
  enableSideDodge     = true,
  kickReach           = 1.65,
  kickLockMs          = 550,
  kickCooldownMs      = 2800,
  feintHoldMs         = 190,
  feintCooldownMs     = 2200,
  sideDodgeDist       = 130,
  sideDodgeMs         = 350,
  sideDodgeCdMs       = 2600,

  steerEnabled        = true,
  steerMinDist        = 4.5,
  steerMaxDist        = 35.0,
  allySepDist         = 2.2,
  unstuckSpeed        = 0.6,
  advanceGraceMs      = 1800,

  antiStandoff        = true,
  standoffSec         = 18,
  standoffMinDist     = 12.0,
  standoffMaxDist     = 75.0,
}

math.randomseed(math.floor(getTime()))

local function clamp01(x)
  if x < 0 then return 0 elseif x > 1 then return 1 end
  return x
end

---------------------------------------------------------------- ALWAYS-ON DIAGNOSTICS & ERROR TRACKING
local _diag = {
  lastFlushMs   = 0,
  fastTicks     = 0,
  tacTicks      = 0,
  aliveBots     = 0,
  blocks        = 0,
  kicks         = 0,
  kickFail      = 0,
  kickDodges    = 0,
  feints        = 0,
  sideDodges    = 0,
  nudges        = 0,
  standoffs     = 0,
  steers        = 0,
  steerBad      = 0,
  errors        = 0,
  steerSamples  = 0,
  firstLogged   = {},
  errorLogged   = {},
}

local function diagReset()
  _diag.lastFlushMs  = getTime()
  _diag.fastTicks    = 0
  _diag.tacTicks     = 0
  _diag.aliveBots    = 0
  _diag.blocks       = 0
  _diag.kicks        = 0
  _diag.kickFail     = 0
  _diag.kickDodges   = 0
  _diag.feints       = 0
  _diag.sideDodges   = 0
  _diag.nudges       = 0
  _diag.standoffs    = 0
  _diag.steers       = 0
  _diag.steerBad     = 0
  _diag.errors       = 0
  _diag.steerSamples = 0
  _diag.firstLogged  = {}
  _diag.errorLogged  = {}
end

-- Always logged once per battle per key (even when debug_messages = false)
local function diagEvent(key, msg)
  if not _diag.firstLogged[key] then
    _diag.firstLogged[key] = true
    safeLog("[AI-ENH][ACT] " .. tostring(msg))
  end
end

-- Always logs unique runtime errors with traceback (prevents log spam in loops)
local function logError(context, err)
  _diag.errors = _diag.errors + 1
  local errKey = tostring(context) .. ":" .. tostring(err):sub(1, 120)
  if not _diag.errorLogged[errKey] then
    _diag.errorLogged[errKey] = true
    safeLog(string.format("[AI-ENH][ERR] %s -> %s", tostring(context), tostring(err)))
  end
end

local function safeRun(context, fn, ...)
  local args = { ... }
  local ok, res = xpcall(function()
    return fn(unpack(args))
  end, function(e)
    if type(debug) == "table" and type(debug.traceback) == "function" then
      return debug.traceback(tostring(e), 2)
    end
    return tostring(e)
  end)
  if not ok then
    logError(context, res)
    return true
  end
  return res
end

local function diagFlush(now)
  local interval = CFG.debug_messages and CFG.diagIntervalMs or CFG.telemetryIntervalMs
  if (now - _diag.lastFlushMs) < interval then return end
  _diag.lastFlushMs = now
  safeLog(string.format(
    "[AI-ENH][STATS] fast=%d tac=%d bots=%d | blk=%d kick=%d(fail=%d) kDodge=%d feint=%d sDodge=%d nudge=%d steer=%d(bad=%d) standoff=%d err=%d",
    _diag.fastTicks, _diag.tacTicks, _diag.aliveBots,
    _diag.blocks, _diag.kicks, _diag.kickFail, _diag.kickDodges,
    _diag.feints, _diag.sideDodges, _diag.nudges,
    _diag.steers, _diag.steerBad, _diag.standoffs, _diag.errors
  ))
  _diag.fastTicks  = 0
  _diag.tacTicks   = 0
  _diag.blocks     = 0
  _diag.kicks      = 0
  _diag.kickFail   = 0
  _diag.kickDodges = 0
  _diag.feints     = 0
  _diag.sideDodges = 0
  _diag.nudges     = 0
  _diag.standoffs  = 0
  _diag.steers     = 0
  _diag.steerBad   = 0
  _diag.errors     = 0
end

---------------------------------------------------------------- ON-SCREEN MESSAGE HELPER (IN-GAME)
local function showMsg(text, color)
  local s = tostring(text or "")
  local col = color or 0x55FF55
  if type(game) == "table" and type(game.display_message) == "function" then
    local ok, err = pcall(game.display_message, s, col)
    if ok then return true end
    safeLog("[AI-ENH][MSG-ERR] game.display_message(s, col): " .. tostring(err))
    ok, err = pcall(game.display_message, s)
    if ok then return true end
    safeLog("[AI-ENH][MSG-ERR] game.display_message(s): " .. tostring(err))
  end
  if type(display_message) == "function" then
    local ok, err = pcall(display_message, s, col)
    if ok then return true end
    safeLog("[AI-ENH][MSG-ERR] display_message(s, col): " .. tostring(err))
    ok, err = pcall(display_message, s)
    if ok then return true end
    safeLog("[AI-ENH][MSG-ERR] display_message(s): " .. tostring(err))
  end
  if type(game) == "table" and type(game.display_log_message) == "function" then
    local ok, err = pcall(game.display_log_message, s, col)
    if ok then return true end
    safeLog("[AI-ENH][MSG-ERR] game.display_log_message(s, col): " .. tostring(err))
    ok, err = pcall(game.display_log_message, s)
    if ok then return true end
    safeLog("[AI-ENH][MSG-ERR] game.display_log_message(s): " .. tostring(err))
  end
  safeLog("[AI-ENH][MSG] " .. s)
  return false
end

---------------------------------------------------------------- UNIVERSAL AUTO-DETECT MOD DATA
local src = debug.getinfo(1, "S").source or ""
src = src:gsub("^@", ""):gsub("\\", "/")

local MOD_PATH = ""
local MOD_NAME = ""
local patterns = {
  "^(.-)/lua/[^/]+$",
  "^(.-)/Lua/[^/]+$",
  "^(.-)/[^/]+%.lua$",
}
for _, pat in ipairs(patterns) do
  local m = src:match(pat)
  if m and m ~= "" then
    MOD_PATH = m:gsub("/+$", "")
    break
  end
end

MOD_NAME = MOD_PATH:match("([^/]+)$") or MOD_PATH
if MOD_NAME == "" then MOD_NAME = "AI Enhancement" end

local RESOLVED_MOD_PATH = ""

local function getCandidatePaths(relPath)
  local list, seen = {}, {}
  local function add(p)
    if p and p ~= "" and not seen[p] then
      seen[p] = true
      list[#list + 1] = p
    end
  end

  if RESOLVED_MOD_PATH ~= "" then
    add(RESOLVED_MOD_PATH .. "/" .. relPath)
    add((RESOLVED_MOD_PATH .. "/" .. relPath):gsub("/", "\\"))
  end

  local absBases = {
    "C:/Program Files (x86)/Steam/steamapps/common/MountBlade Warband/Modules/" .. MOD_NAME,
    "C:/Program Files/Steam/steamapps/common/MountBlade Warband/Modules/" .. MOD_NAME,
    "D:/Steam/steamapps/common/MountBlade Warband/Modules/" .. MOD_NAME,
    "D:/SteamLibrary/steamapps/common/MountBlade Warband/Modules/" .. MOD_NAME,
    "E:/Steam/steamapps/common/MountBlade Warband/Modules/" .. MOD_NAME,
    "E:/SteamLibrary/steamapps/common/MountBlade Warband/Modules/" .. MOD_NAME,
  }
  for _, b in ipairs(absBases) do
    add(b .. "/" .. relPath)
    add((b .. "/" .. relPath):gsub("/", "\\"))
  end

  local relBases = {
    MOD_PATH,
    "Modules/" .. MOD_NAME,
    "./Modules/" .. MOD_NAME,
    "../Modules/" .. MOD_NAME,
    "..",
  }
  for _, b in ipairs(relBases) do
    if b and b ~= "" then
      add(b .. "/" .. relPath)
      add((b .. "/" .. relPath):gsub("/", "\\"))
    end
  end

  return list
end

local loggedOpenFail = {}
local function openModFile(relPath, mode)
  mode = mode or "r"
  local lastErr = "no path"
  local tried = {}
  for _, p in ipairs(getCandidatePaths(relPath)) do
    local f, err = io.open(p, mode)
    if f then
      local normalized = p:gsub("\\", "/")
      local base = normalized:sub(1, -(#relPath + 2))
      if base ~= "" and base ~= RESOLVED_MOD_PATH then
        RESOLVED_MOD_PATH = base
        safeLog("[AI-ENH][BOOT] Auto-resolved module path: " .. RESOLVED_MOD_PATH)
      end
      return f, p
    end
    if err then lastErr = err end
    tried[#tried + 1] = tostring(p) .. " => " .. tostring(err)
  end
  if not loggedOpenFail[relPath .. ":" .. mode] then
    loggedOpenFail[relPath .. ":" .. mode] = true
    safeLog(string.format("[AI-ENH][WARN] Failed '%s' (%s). First errors:", relPath, mode))
    for i = 1, math.min(6, #tried) do
      safeLog("[AI-ENH][WARN]   " .. tried[i])
    end
  end
  return nil, lastErr
end

do
  local probe = openModFile("actions.txt", "r")
  if probe then
    probe:close()
    safeLog("[AI-ENH][BOOT] Module path verified: " .. RESOLVED_MOD_PATH)
  else
    safeLog("[AI-ENH][WARN] Direct .txt read unavailable. MOD_NAME=" .. MOD_NAME .. " MOD_PATH=" .. tostring(MOD_PATH))
  end
end

---------------------------------------------------------------- AUTO-DETECT KICK ANIMS
local KICK_ANIMS = {}
local kickAnimCount = 0
do
  local f = openModFile("actions.txt", "r")
  if f then
    local idx = -1
    for line in f:lines() do
      local name = line:match("^%s*([%w_]+)%s+%d+")
      if name then
        idx = idx + 1
        if name == "kick_right_leg" or name == "kick_left_leg" then
          KICK_ANIMS[idx] = true
          kickAnimCount = kickAnimCount + 1
        end
      end
    end
    f:close()
    safeLog("[AI-ENH][BOOT] Kick anims loaded from actions.txt (count=" .. tostring(kickAnimCount) .. ")")
  else
    safeLog("[AI-ENH][WARN] Kick dodge disabled until actions.txt is readable (count=0)")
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
    if troop and troop >= 0 and not game.troop_is_hero(troop) then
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
  safeLog(string.format("[AI-ENH][CALIB] profRef=%d levelRef=%d (sampleBots=%d)", CFG.profRef, CFG.levelRef, #aliveAgents))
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
      row = {}; grid[cx] = row
    end
    local cell = row[cy]
    if not cell then
      cell = {}; row[cy] = cell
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
          for i = 1, #cell do fn(cell[i]) end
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
  return isHuman(a) and isAlive(a)
      and game.agent_is_non_player(a) and (game.agent_get_horse(0, a) or -1) < 0
end

---------------------------------------------------------------- STATE TABLES & MISSION RESET
local nudging          = {}
local dodges           = {}
local pendingBlk       = {}
local blockStart       = {}
local planState        = {}
local steering         = {}
local stuckSide        = {}
local lastMovingMs     = {}
local lastTargetDist   = {}
local lastAliveCnt     = 0
local lastKillMs       = 0
local lastWatchMs      = 0
local missionAnnounced = false
local function resetBattleState()
  nudging          = {}
  dodges           = {}
  pendingBlk       = {}
  blockStart       = {}
  planState        = {}
  steering         = {}
  stuckSide        = {}
  lastMovingMs     = {}
  lastTargetDist   = {}
  lastAliveCnt     = 0
  lastKillMs       = getTime()
  lastWatchMs      = 0
  missionAnnounced = false
  diagReset()
end

local function getPlan(a)
  local st = planState[a]
  if not st then
    st = { goal = "PressAttack", plan = {}, cdKick = 0, cdFeint = 0, cdDodge = 0, cdKickDodge = 0 }
    planState[a] = st
  end
  return st
end

---------------------------------------------------------------- MISSION TEMPLATE CHECK
local tmplNameCache = {}
local tmplNamesLoaded = false
local tmplNameCount = 0
local function getMissionTemplateName(tmpl)
  if not tmpl or tmpl < 0 then return nil end
  if not tmplNamesLoaded then
    tmplNamesLoaded = true
    local f = openModFile("mission_templates.txt", "r")
    if f then
      local idx = -1
      for line in f:lines() do
        local name = line:match("^mst_([%w_]+)")
        if name then
          idx = idx + 1
          tmplNameCache[idx] = name
          tmplNameCount = tmplNameCount + 1
        end
      end
      f:close()
      safeLog("[AI-ENH][BOOT] Loaded mission_templates.txt names (count=" .. tostring(tmplNameCount) .. ")")
    else
      safeLog("[AI-ENH][WARN] mission_templates.txt unreadable; field/peaceful filters will return false")
    end
  end
  return tmplNameCache[tmpl]
end
local function checkFieldMission(tmpl)
  local name = getMissionTemplateName(tmpl)
  return (name == "lead_charge" or name == "quick_battle_battle")
end
local PEACEFUL_MISSIONS = {
  town_default           = true,
  visit_town_castle      = true,
  meeting_merchant       = true,
  castle_visit           = true,
  village_center         = true,
  conversation_encounter = true,
  wedding                = true,
  town_center            = true,
}
local function isPeacefulMission(tmpl)
  local name = getMissionTemplateName(tmpl)
  return (name ~= nil and PEACEFUL_MISSIONS[name] == true)
end

---------------------------------------------------------------- ANTI-STANDOFF WATCHDOG
local function getPlayerTeam()
  if game.get_player_agent_no then
    game.get_player_agent_no(0)
    local p = game.reg[0]
    if p and p >= 0 and (not game.agent_is_active or game.agent_is_active(p)) and isAlive(p) then
      return game.agent_get_team(0, p)
    end
  end
  return -1
end
local function updateStandoffWatchdog(tmpl, alive, pos, team, now)
  if not CFG.antiStandoff or not checkFieldMission(tmpl) then return end
  if not game.team_give_order then return end
  local count = #alive
  if lastAliveCnt == 0 or count < lastAliveCnt then
    lastKillMs = now
  end
  lastAliveCnt = count
  if (now - lastKillMs) < (CFG.standoffSec * 1000) then return end
  if (now - lastWatchMs) < 3000 then return end

  for i = 1, #alive do
    local a = alive[i]
    local t = game.agent_ai_get_look_target(0, a)
    if t and t >= 0 and pos[t] and team[t] ~= team[a] then
      local dx = pos[a][1] - pos[t][1]
      local dy = pos[a][2] - pos[t][2]
      if (dx * dx + dy * dy) <= 64.0 then
        lastKillMs = now
        return
      end
    end
  end

  local sumX, sumY, cnt = {}, {}, {}
  for _, a in ipairs(alive) do
    local t = team[a]
    sumX[t] = (sumX[t] or 0) + pos[a][1]
    sumY[t] = (sumY[t] or 0) + pos[a][2]
    cnt[t]  = (cnt[t] or 0) + 1
  end
  local teams = {}
  for t, c in pairs(cnt) do
    if c > 0 then teams[#teams + 1] = t end
  end
  if #teams < 2 then return end

  local t1, t2 = teams[1], teams[2]
  local cx1, cy1 = sumX[t1] / cnt[t1], sumY[t1] / cnt[t1]
  local cx2, cy2 = sumX[t2] / cnt[t2], sumY[t2] / cnt[t2]
  local dx, dy = cx2 - cx1, cy2 - cy1
  local gap = math.sqrt(dx * dx + dy * dy)

  if gap <= CFG.standoffMaxDist then
    local playerTeam = getPlayerTeam()
    -- Once armies are within 48m, ALWAYS issue Charge (3) so clashing lines never pull back to reform
    local order = (gap <= 48.0) and 3 or 7
    local orderedTeams = {}
    if game.set_show_messages then game.set_show_messages(0) end
    for _, t in ipairs(teams) do
      if t ~= playerTeam then
        game.team_give_order(t, 0, order)
        game.team_give_order(t, 2, order)
        orderedTeams[#orderedTeams + 1] = tostring(t)
      end
    end
    if game.set_show_messages then game.set_show_messages(1) end
    lastWatchMs = now
    _diag.standoffs = _diag.standoffs + 1
    safeLog(string.format(
      "[AI-ENH][ACT] Standoff Watchdog gap=%.1fm order=%d playerTeam=%d ordered=[%s]",
      gap, order, playerTeam, table.concat(orderedTeams, ",")
    ))
  end
end

---------------------------------------------------------------- OPEN-FIELD STEERING
local function updateFieldSteering(tmpl, alive, pos, team, grid, now)
  if not CFG.steerEnabled or not checkFieldMission(tmpl) then return end
  local sepDistSq = CFG.allySepDist * CFG.allySepDist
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
  for _, a in ipairs(alive) do
    if game.agent_is_non_player(a) and not nudging[a] and not dodges[a] then
      local t = game.agent_ai_get_look_target(0, a)
      if t and t >= 0 and pos[t] and team[t] ~= team[a] then
        local ax, ay = pos[a][1], pos[a][2]
        local dx, dy = pos[t][1] - ax, pos[t][2] - ay
        local d = math.sqrt(dx * dx + dy * dy)
        if d > CFG.steerMinDist and d < CFG.steerMaxDist then
          game.agent_get_speed(1, a)
          local spd = math.sqrt((game.preg[1].o.x) ^ 2 + (game.preg[1].o.y) ^ 2)
          local prev = lastTargetDist[a]
          local isClosing = prev and prev.target == t and (prev.dist - d) > 0.12
          lastTargetDist[a] = { target = t, dist = d }
          local isMoving = (spd >= CFG.unstuckSpeed) or isClosing
          if isMoving then
            lastMovingMs[a] = now
            stuckSide[a] = nil
          end
          local recentlyAdvancing = lastMovingMs[a] and ((now - lastMovingMs[a]) <= CFG.advanceGraceMs)
          if isMoving or recentlyAdvancing then
            local ux, uy = dx / d, dy / d
            local rx, ry = uy, -ux
            local sepX, sepY, neighbors = 0, 0, 0
            if isMoving then
              forEachNearby(grid, ax, ay, function(other)
                if other ~= a and team[other] == team[a] then
                  local adx, ady = ax - pos[other][1], ay - pos[other][2]
                  local adSq = adx * adx + ady * ady
                  if adSq > 0.0025 and adSq < sepDistSq then
                    local ad = math.sqrt(adSq)
                    local weight = (CFG.allySepDist - ad) / CFG.allySepDist
                    sepX = sepX + (adx / ad) * weight
                    sepY = sepY + (ady / ad) * weight
                    neighbors = neighbors + 1
                  end
                end
              end)
            end
            local sidestep = 0
            if not isMoving and recentlyAdvancing then
              stuckSide[a] = stuckSide[a] or ((a % 2 == 0) and 1 or -1)
              sidestep = stuckSide[a] * 3.0
            end
            if neighbors > 0 or sidestep ~= 0 then
              local lat = (sepX * rx + sepY * ry) * 2.0 + sidestep
              local wx = ax + ux * 5.0 + rx * lat
              local wy = ay + uy * 5.0 + ry * lat
              game.agent_get_position(2, a)
              local p = game.preg[2]
              p.o.x = wx
              p.o.y = wy
              game.preg[2] = p
              local chk = game.preg[2].o
              if math.abs(chk.x - wx) > 0.1 or math.abs(chk.y - wy) > 0.1 then
                _diag.steerBad = _diag.steerBad + 1
                diagEvent("steer_bad", string.format("STEER register write FAILED: wanted (%.1f,%.1f) got (%.1f,%.1f)", wx, wy, chk.x, chk.y))
              end
              _diag.steers = _diag.steers + 1
              if CFG.debug_messages and _diag.steerSamples < 6 then
                _diag.steerSamples = _diag.steerSamples + 1
                safeLog(string.format("[AI-ENH][STEER] agent=%d at=(%.1f,%.1f) dest=(%.1f,%.1f) enemy=(%.1f,%.1f) enemyDist=%.1f",
                  a, ax, ay, wx, wy, pos[t][1], pos[t][2], d))
              end
              game.agent_set_scripted_destination(a, 2, 1, 0)
              steering[a] = now + 450
            end
          else
            stuckSide[a] = nil
          end
        else
          lastTargetDist[a] = nil
          lastMovingMs[a]   = nil
          stuckSide[a]      = nil
        end
      end
    end
  end
end

---------------------------------------------------------------- UTILITY AI & ACTION PLANNER
local function evaluateUtilityAndPlan(a, target, dist, nearbyEnemies, now)
  if game.agent_is_alarmed and not game.agent_is_alarmed(a) then return end
  local st = getPlan(a)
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
  local uBreakTurtle = 0
  if CFG.enableKick and targetDef ~= 0 and dist <= CFG.kickReach and now >= st.cdKick then
    local tNorm = clamp01(turtleSec / 0.8)
    uBreakTurtle = (0.65 + 0.35 * (tNorm * tNorm)) * (0.55 + 0.45 * sk)
  end
  local uEvade = 0
  if isElite and CFG.enableSideDodge and now >= st.cdDodge and dist <= 2.4 then
    local outnum = clamp01((nearbyEnemies - 1) * 0.45)
    uEvade = clamp01((dmgTaken * dmgTaken) * 0.8 + outnum * 0.75)
  end
  local uBait = 0
  if isElite and CFG.enableFeint and targetDef == 0 and now >= st.cdFeint and dist >= 1.25 and dist <= 2.35 and game.agent_get_attack_action(0, target) == 0 then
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
    diagEvent("plan_kick",
      string.format("Planned BreakTurtle (Kick) agent=%d target=%d dist=%.2f score=%.2f", a, target, dist, bestScore))
  elseif bestGoal == "BaitAndCounter" then
    local slashDir = (math.random() < 0.5) and 1 or 2
    st.plan = {
      { act = "FeintReady", untilMs = now + CFG.feintHoldMs },
      { act = "FeintSlash", dir = slashDir },
    }
    st.cdFeint = now + CFG.feintCooldownMs
    diagEvent("plan_feint", string.format("Planned BaitAndCounter (Feint) agent=%d target=%d dist=%.2f", a, target, dist))
  elseif bestGoal == "EvadeAndReposition" then
    local side = (math.random() < 0.5) and CFG.sideDodgeDist or -CFG.sideDodgeDist
    st.plan = {
      { act = "SideDodge", side = side,            untilMs = now + CFG.sideDodgeMs },
      { act = "Guard",     dir = math.random(0, 3) },
    }
    st.cdDodge = now + CFG.sideDodgeCdMs
    diagEvent("plan_evade",
      string.format("Planned EvadeAndReposition (SideDodge) agent=%d target=%d dist=%.2f", a, target, dist))
  end
end

---------------------------------------------------------------- BEHAVIOR TREE (FAST TICK 0.05s)
local function onFastTick(tmpl)
  if not CFG.enabled or isPeacefulMission(tmpl) then return true end
  local now = getTime()
  _diag.fastTicks = _diag.fastTicks + 1
  for a, dInfo in pairs(dodges) do
    local stopNow = (not isAlive(a)) or (now >= dInfo.expire)
    if not stopNow and dInfo.sx and dInfo.sy then
      game.agent_get_position(1, a)
      local cur = game.preg[1].o
      local dx, dy = cur.x - dInfo.sx, cur.y - dInfo.sy
      if (dx * dx + dy * dy) >= 0.42 or (dInfo.isKickDodge and dInfo.target and not isKicking(dInfo.target)) then
        stopNow = true
      end
    end
    if stopNow then
      if isAlive(a) and not nudging[a] then
        game.agent_clear_scripted_mode(a)
        game.agent_force_rethink(a)
      end
      dodges[a] = nil
    end
  end
  for ag in game.agentsIt() do
    local a = getAgentId(ag)
    if a and isHuman(a, ag) and isAlive(a, ag) and (game.agent_get_horse(0, a) or -1) < 0 then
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
      local stA = planState[a]
      local aLocked = stA and stA.plan[1] and stA.plan[1].act == "KickLock"
      if not e and (atk == 1 or atk == 2) and not aLocked then
        local def = game.agent_ai_get_look_target(0, a)
        local stD = def and planState[def]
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
          _diag.blocks = _diag.blocks + 1
          diagEvent("block", string.format("First BLOCK issued by agent=%d dir=%d", d, e.cmd))
        end
      end
      if game.agent_is_non_player(a) and not nudging[a] then
        local target = game.agent_ai_get_look_target(0, a)
        if target and target >= 0 and isHuman(target) and isAlive(target) then
          if game.agent_get_team(0, a) ~= game.agent_get_team(0, target) then
            local sk = getSkill(a)
            local dist = getDist(a, target)
            local stBot = getPlan(a)
            if dist <= CFG.kickDodgeDist and isKicking(target) and not dodges[a] and now >= stBot.cdKickDodge then
              if math.random() < (0.35 + 0.65 * sk) then
                stBot.plan = {}
                stBot.cdKickDodge = now + CFG.kickDodgeCdMs
                game.agent_get_position(3, a)
                local startPos = game.preg[3].o
                local sx, sy = startPos.x, startPos.y
                local side = (math.random() < 0.5) and 85 or -85
                game.position_move_x(3, side)
                game.position_move_y(3, -35)
                game.agent_set_scripted_destination(a, 3, 1, 0)
                dodges[a] = {
                  expire      = now + CFG.kickDodgeMs,
                  sx          = sx,
                  sy          = sy,
                  target      = target,
                  isKickDodge = true,
                }
                _diag.kickDodges = _diag.kickDodges + 1
                diagEvent("kick_dodge", string.format("First KICK DODGE by agent=%d vs target=%d", a, target))
              end
            elseif stA and #stA.plan > 0 then
              local step = stA.plan[1]
              if step.act == "Kick" then
                if dist <= CFG.kickReach and atk ~= 2 and atk ~= 3 then
                  game.agent_set_defend_action(a, -2, 0)
                  game.agent_set_attack_action(a, -2, 0)
                  if type(game.agent_kick) == "function" then
                    local ok, err = pcall(game.agent_kick, a)
                    if ok then
                      _diag.kicks = _diag.kicks + 1
                      diagEvent("kick_ok",
                        string.format("First KICK executed by agent=%d vs target=%d dist=%.2f", a, target, dist))
                    else
                      _diag.kickFail = _diag.kickFail + 1
                      diagEvent("kick_err", "game.agent_kick FAILED: " .. tostring(err))
                    end
                  else
                    _diag.kickFail = _diag.kickFail + 1
                    diagEvent("kick_missing",
                      "game.agent_kick is NOT available in this WSE2 build (" .. type(game.agent_kick) .. ")")
                  end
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
                _diag.feints = _diag.feints + 1
                diagEvent("feint", string.format("First FEINT SLASH executed by agent=%d dir=%d", a, step.dir))
                table.remove(stA.plan, 1)
              elseif step.act == "SideDodge" then
                if not dodges[a] then
                  game.agent_get_position(3, a)
                  local startPos = game.preg[3].o
                  local sx, sy = startPos.x, startPos.y
                  game.position_move_x(3, step.side)
                  game.position_move_y(3, 0)
                  game.agent_set_scripted_destination(a, 3, 1, 0)
                  dodges[a] = {
                    expire      = step.untilMs,
                    sx          = sx,
                    sy          = sy,
                    target      = target,
                    isKickDodge = false,
                  }
                  _diag.sideDodges = _diag.sideDodges + 1
                  diagEvent("side_dodge", string.format("First SIDE DODGE executed by agent=%d side=%d", a, step.side))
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
  diagFlush(now)
  return true
end

---------------------------------------------------------------- TACTICAL TICK (0.20s)
local function onTacticalTick(tmpl)
  if not CFG.enabled or isPeacefulMission(tmpl) then return true end
  local now = getTime()
  _diag.tacTicks = _diag.tacTicks + 1
  local pos, team, alive = {}, {}, {}
  if CFG.debug_messages and _diag.tacTicks == 5 then
    local cnt = 0
    for ag in game.agentsIt() do
      cnt = cnt + 1
      if cnt == 1 then
        local a = getAgentId(ag)
        safeLog(string.format(
          "[AI-ENH][PROBE] type=%s id=%s human=%s alive=%s horse=%s",
          type(ag),
          tostring(a),
          tostring(a and isHuman(a, ag)),
          tostring(a and isAlive(a, ag)),
          tostring(a and game.agent_get_horse(0, a))
        ))
      end
    end
    safeLog("[AI-ENH][PROBE] total agents yielded by agentsIt = " .. tostring(cnt))
  end
  for ag in game.agentsIt() do
    local a = getAgentId(ag)
    if a and isHuman(a, ag) and isAlive(a, ag) and (game.agent_get_horse(0, a) or -1) < 0 then
      game.agent_get_position(1, a)
      local o = game.preg[1].o
      pos[a] = { o.x, o.y }
      team[a] = game.agent_get_team(0, a)
      alive[#alive + 1] = a
    end
  end
  _diag.aliveBots = #alive
  if #alive == 0 then return true end
  if not calibrated then autoCalibrateStats(alive) end
  local grid = buildSpatialGrid(alive, pos)
  updateStandoffWatchdog(tmpl, alive, pos, team, now)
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
            _diag.nudges = _diag.nudges + 1
            diagEvent("nudge", string.format("First GANG-UP NUDGE agent=%d redirected to target=%d", a, bestTarget))
          end
        end
      end
    end
  end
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
  return true
end

---------------------------------------------------------------- REGISTER TRIGGERS
local TI_BEFORE_MISSION_START = -1
local numTemplates = game.getNumTemplates()
for i = 0, numTemplates - 1 do
  game.addTrigger(i, TI_BEFORE_MISSION_START, 0, 0, function()
    return safeRun("resetBattleState", resetBattleState)
  end)
  game.addTrigger(i, 0, 0, 0, function()
    if not missionAnnounced then
      missionAnnounced = true
      local tName = tostring(getMissionTemplateName(i) or "unknown")
      safeLog(string.format(
        "[AI-ENH][MISSION] START tmpl=%d name=%s field=%s peaceful=%s enabled=%s",
        i, tName, tostring(checkFieldMission(i)), tostring(isPeacefulMission(i)), tostring(CFG.enabled)
      ))
      showMsg("AI Enhancement: Active")
    end
    return true
  end)
  game.addTrigger(i, CFG.fastTick, 0, 0, function()
    return safeRun("onFastTick", onFastTick, i)
  end)
  game.addTrigger(i, CFG.tacticalTick, 0, 0, function()
    return safeRun("onTacticalTick", onTacticalTick, i)
  end)
end

---------------------------------------------------------------- ALWAYS-ON STARTUP SNAPSHOT
safeLog(string.format(
  "[AI-ENH][BOOT] Loaded mod=%s templates=%d enabled=%s debug=%s kick=%s feint=%s sDodge=%s steer=%s standoff=%s",
  tostring(MOD_NAME), numTemplates,
  tostring(CFG.enabled), tostring(CFG.debug_messages),
  tostring(CFG.enableKick), tostring(CFG.enableFeint), tostring(CFG.enableSideDodge),
  tostring(CFG.steerEnabled), tostring(CFG.antiStandoff)
))
safeLog(string.format(
  "[AI-ENH][BOOT] APIs agentsIt=%s kick=%s order=%s setDest=%s setDef=%s setAtk=%s clearMode=%s rethink=%s msg=%s",
  type(game.agentsIt), type(game.agent_kick), type(game.team_give_order),
  type(game.agent_set_scripted_destination), type(game.agent_set_defend_action),
  type(game.agent_set_attack_action), type(game.agent_clear_scripted_mode),
  type(game.agent_force_rethink), type(game.display_message)
))

---------------------------------------------------------------- MAIN MENU API CHECK (DEBUG ONLY)
if CFG.debug_messages then
  for k, v in pairs(game) do
    if tostring(k):lower():find("msg") or tostring(k):lower():find("message") then
      safeLog("[AI-ENH][API] game." .. tostring(k) .. " = " .. type(v))
    end
  end
  for k, v in pairs(_G) do
    local low = tostring(k):lower()
    if low:find("frame") or low:find("tick") or low:find("window") or low:find("menu") or low:find("hook") or low:find("prsnt") then
      safeLog("[AI-ENH][G] " .. tostring(k) .. " = " .. type(v))
    end
  end
  for k, v in pairs(game) do
    local low = tostring(k):lower()
    if low:find("frame") or low:find("tick") or low:find("window") or low:find("menu") or low:find("hook") or low:find("prsnt") or low:find("overlay") then
      safeLog("[AI-ENH][GAME] game." .. tostring(k) .. " = " .. type(v))
    end
  end
end

---------------------------------------------------------------- MAIN MENU ANNOUNCEMENT
if type(game) == "table" and type(game.display_message) == "function" then
  pcall(game.display_message, "AI Enhancement: Loaded", 0x55FF55)
end