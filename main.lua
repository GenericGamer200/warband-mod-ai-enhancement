-- main.lua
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

local unpackArgs = table.unpack or unpack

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

-- Safe active check (MUST run before engine-level agent_* opcodes like 1702/1732/1735
-- to prevent WSE2 SCRIPT ERROR: Invalid Agent ID spam in rgl_log.txt)
local function isActiveAgent(a, ag)
  if type(a) ~= "number" or a < 0 then return false end
  if type(ag) ~= "number" and ag ~= nil then
    local fn = ag.isActive
    if type(fn) == "function" then
      local ok, res = pcall(fn, ag)
      if ok then return res == true end
    end
  end
  if type(game) == "table" and type(game.agent_is_active) == "function" then
    local ok, res = pcall(game.agent_is_active, a)
    if ok then return res == true or res == 1 end
    return false
  end
  return true
end

-- Safe human check (handles both WSE2 Agent userdata and numeric agent IDs)
local function isHuman(a, ag)
  if not isActiveAgent(a, ag) then return false end
  if type(ag) ~= "number" and ag ~= nil then
    local fn = ag.isHuman
    if type(fn) == "function" then
      local ok, res = pcall(fn, ag)
      if ok then return res == true end
    end
  end
  if type(game) == "table" and type(game.agent_is_human) == "function" then
    local ok, res = pcall(game.agent_is_human, a)
    if ok then return res == true or res == 1 end
  end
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
  if not isActiveAgent(a, ag) then return false end
  if type(ag) ~= "number" and ag ~= nil then
    local fn = ag.isAlive
    if type(fn) == "function" then
      local ok, res = pcall(fn, ag)
      if ok then return res == true end
    end
  end
  if type(game) == "table" and type(game.agent_is_alive) == "function" then
    local ok, res = pcall(game.agent_is_alive, a)
    if ok then return res == true or res == 1 end
  end
  if type(game) == "table" and type(game.store_agent_hit_points) == "function" then
    local ok, hp = pcall(game.store_agent_hit_points, 0, a, 0)
    if ok and type(hp) == "number" then return hp > 0 end
  end
  return false
end

-- Safe alarmed check (handles boolean and 0/1 numeric returns)
local function isAlarmed(a)
  if type(game) ~= "table" or type(game.agent_is_alarmed) ~= "function" then return true end
  local ok, res = pcall(game.agent_is_alarmed, a)
  if not ok then return true end
  return res == true or res == 1
end

---------------------------------------------------------------- user configurable (EDIT HERE)
local CFG = {
  enabled               = true,  -- Master switch for the whole mod; on to enable AI changes, off to disable everything
  debug_messages        = false, -- Extra verbose logging in rgl_log; on for deep debugging, off for clean logs
  diagIntervalMs        = 5000,  -- Stats log delay while debug_messages is on; raise for fewer logs, lower for more frequent logs
  telemetryIntervalMs   = 15000, -- Stats log delay during normal play; raise for fewer logs, lower for more frequent logs

  fastTick              = 0.05,  -- How often bots check blocks, kicks, and dodges (sec); raise for better FPS, lower for faster reflexes
  tacticalTick          = 0.20,  -- How often gang-up, Utility AI, steering, and commander run (sec); raise for better FPS, lower for faster reactions

  eliteMinSkill         = 0.40,  -- Skill score needed to use feints and side dodges; raise so fewer bots are elite, lower so more bots are elite

  -- Gang-up limiter
  reach                 = 3.5,            -- Distance where bots count as attacking a target (m); raise to limit from farther out, lower for closer crowding
  cap                   = 3,              -- Max bots allowed to dogpile one target; raise for more swarming, lower for cleaner duels
  searchDist            = 5.5,            -- Range to look for a new target when redirecting (m); raise to redirect farther, lower to keep bots nearby
  nudgeMs               = 450,            -- Time a redirected bot stays nudged toward the new target (ms); raise for longer push, lower for quicker release

  profRef               = 200,            -- Weapon proficiency equal to 100% skill (auto-raised); raise to make bots scale lower, lower to make bots scale higher
  levelRef              = 40,             -- Troop level equal to 100% skill (auto-raised); raise to make bots scale lower, lower to make bots scale higher
  profWeight            = 0.75,           -- How much proficiency vs level affects skill; raise to favor proficiency, lower to favor level

  blockReach            = 2.6,            -- Max distance where bots react with a block (m); raise for earlier blocks, lower for closer-only blocks
  blockMs               = 400,            -- How long a bot holds a block (ms); raise for longer guard, lower for shorter guard
  reactChance           = { 0.80, 0.97 }, -- {min, max} chance to attempt a block by skill; raise for tougher defense, lower for easier hits
  reactMs               = { 260, 100 },   -- {min, max} delay before blocking by skill (ms); raise for slower defense, lower for faster defense
  dirAccuracy           = { 0.96, 0.98 }, -- {min, max} chance to block the right direction by skill; raise for tighter blocks, lower for more mistakes
  jitter                = 0.15,           -- Random variation on block timing; raise for less predictable bots, lower for more consistent bots
  kickDodgeDist         = 1.65,           -- Max distance where bots dodge an incoming kick (m); raise for wider triggers, lower for point-blank only
  kickDodgeMs           = 220,            -- How long a kick-dodge sidestep lasts (ms); raise for wider dodges, lower for shorter hops
  kickDodgeCdMs         = 2400,           -- Cooldown between kick dodges (ms); raise for rarer dodges, lower for more frequent dodges

  enableKick            = true,           -- Allows bots to kick turtling enemies; on for kick breaks, off to disable bot kicks
  enableFeint           = true,           -- Allows elite bots to feint attacks; on for feints, off to disable bot feints
  enableSideDodge       = true,           -- Allows elite bots to sidestep pressure; on for side dodges, off to disable side dodges
  kickReach             = 1.65,           -- Max distance where bots try to kick (m); raise for earlier kicks, lower for closer kicks
  kickLockMs            = 550,            -- Delay after kicking before the follow-up slash (ms); raise for slower follow-ups, lower for faster follow-ups
  kickCooldownMs        = 2800,           -- Cooldown between bot kicks (ms); raise for rarer kicks, lower for more frequent kicks
  feintHoldMs           = 190,            -- How long a bot holds a fake windup (ms); raise for slower feints, lower for snappier feints
  feintCooldownMs       = 2200,           -- Cooldown between bot feints (ms); raise for rarer feints, lower for more frequent feints
  sideDodgeDist         = 130,            -- Sideways step distance for elite dodge (cm); raise for wider dodges, lower for tighter dodges
  sideDodgeMs           = 350,            -- How long a side dodge movement lasts (ms); raise for longer dodges, lower for shorter dodges
  sideDodgeCdMs         = 2600,           -- Cooldown between side dodges (ms); raise for rarer dodges, lower for more frequent dodges

  steerEnabled          = true,           -- Spreads charging bots around allies; on for smoother charges, off for vanilla clumping
  steerMinDist          = 4.5,            -- Distance to stop steering near an enemy (m); raise to release earlier, lower to steer closer
  steerMaxDist          = 35.0,           -- Max distance to start steering toward an enemy (m); raise to steer farther out, lower for closer only
  allySepDist           = 2.2,            -- Personal space kept from nearby allies while steering (m); raise for looser spacing, lower for tighter spacing
  unstuckSpeed          = 0.6,            -- Minimum speed considered moving (m/s); raise to trigger unstuck sooner, lower to trigger less often
  advanceGraceMs        = 1800,           -- Time a stopped bot keeps trying to sidestep allies (ms); raise for longer retries, lower for shorter retries

  -- Commander BT Formation System
  cmdEnabled            = true,  -- Master switch for Commander BT; on for leader handoffs and stalemate breaks, off to leave vanilla/mods alone
  cmdAfterKoUseAdvance  = true,  -- If player is KO'd and formation is active, respect player choice and use Advance (5) instead of forcing Charge (2)
  cmdAdvanceStepMs      = 2500,  -- How often Advance (5) is re-issued when advancing in post-KO formation before melee contact (ms)
  cmdVerboseLog         = true,  -- Logs commander elections, INT scaling, and orders; on for detailed logs, off for quiet logs
  cmdMinTickMs          = 1000,  -- Fastest commander check rate for high INT (ms); raise for slower checks, lower for faster reactions
  cmdMaxTickMs          = 5000,  -- Slowest commander check rate for low INT (ms); raise for slower checks, lower for faster reactions
  cmdMinStalemateMs     = 15000, -- Shortest wait before high INT breaks a stalemate (ms); raise for more patience, lower to attack sooner
  cmdMaxStalemateMs     = 40000, -- Longest wait before low INT breaks a stalemate (ms); raise for more patience, lower to attack sooner
  cmdMinTransferDelayMs = 2000,  -- Shortest pause when high INT takes over command (ms); raise for longer delay, lower for quicker takeover
  cmdMaxTransferDelayMs = 6000,  -- Longest pause when low INT takes over command (ms); raise for longer delay, lower for quicker takeover
  cmdBaseSpotRadius     = 65.0,  -- Spotting range for low INT commanders (m); raise to spot enemies farther out, lower for shorter vision
  cmdMaxSpotRadius      = 140.0, -- Spotting range for high INT commanders (m); raise to spot enemies farther out, lower for shorter vision
  cmdMeleeCloseDist     = 28.0,  -- Enemy distance that triggers close engagement order (m); raise to advance/charge earlier, lower to hold longer
  cmdInterventionCdMs   = 6000,  -- Minimum wait between commander order overrides (ms); raise for fewer overrides, lower for quicker re-orders
  cmdStatTacticsWeight  = 0.60,  -- How much Tactics counts when picking a leader; raise to favor Tactics, lower to favor INT
  cmdStatIntWeight      = 0.40,  -- How much INT counts when picking a leader; raise to favor INT, lower to favor Tactics
  cmdIntRef             = 30,    -- INT value treated as 100% scaling ceiling (auto-raised); raise to slow scaling, lower to boost scaling
}

---------------------------------------------------------------- end of user configurable

math.randomseed(math.floor(getTime()))

local function clamp(x, lo, hi)
  if x < lo then return lo elseif x > hi then return hi end
  return x
end

local function clamp01(x)
  return clamp(x, 0, 1)
end

---------------------------------------------------------------- ALWAYS-ON DIAGNOSTICS & ERROR TRACKING
local _diag = {
  lastFlushMs  = 0,
  fastTicks    = 0,
  tacTicks     = 0,
  aliveBots    = 0,
  blocks       = 0,
  kicks        = 0,
  kickFail     = 0,
  kickDodges   = 0,
  feints       = 0,
  sideDodges   = 0,
  nudges       = 0,
  steers       = 0,
  steerBad     = 0,
  cmdEvals     = 0,
  cmdOrders    = 0,
  cmdElections = 0,
  errors       = 0,
  steerSamples = 0,
  firstLogged  = {},
  errorLogged  = {},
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
  _diag.steers       = 0
  _diag.steerBad     = 0
  _diag.cmdEvals     = 0
  _diag.cmdOrders    = 0
  _diag.cmdElections = 0
  _diag.errors       = 0
  _diag.steerSamples = 0
  _diag.firstLogged  = {}
  _diag.errorLogged  = {}
end

local function diagEvent(key, msg)
  if not _diag.firstLogged[key] then
    _diag.firstLogged[key] = true
    safeLog("[AI-ENH][ACT] " .. tostring(msg))
  end
end

local function cmdLog(msg)
  if CFG.cmdVerboseLog then
    safeLog("[AI-ENH][CMD] " .. tostring(msg))
  end
end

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
    return fn(unpackArgs(args))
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
    "[AI-ENH][STATS] fast=%d tac=%d bots=%d | blk=%d kick=%d(fail=%d) kDodge=%d feint=%d sDodge=%d nudge=%d steer=%d(bad=%d) | cmdEval=%d cmdOrd=%d cmdElec=%d err=%d",
    _diag.fastTicks, _diag.tacTicks, _diag.aliveBots,
    _diag.blocks, _diag.kicks, _diag.kickFail, _diag.kickDodges,
    _diag.feints, _diag.sideDodges, _diag.nudges,
    _diag.steers, _diag.steerBad,
    _diag.cmdEvals, _diag.cmdOrders, _diag.cmdElections, _diag.errors
  ))
  _diag.fastTicks    = 0
  _diag.tacTicks     = 0
  _diag.blocks       = 0
  _diag.kicks        = 0
  _diag.kickFail     = 0
  _diag.kickDodges   = 0
  _diag.feints       = 0
  _diag.sideDodges   = 0
  _diag.nudges       = 0
  _diag.steers       = 0
  _diag.steerBad     = 0
  _diag.cmdEvals     = 0
  _diag.cmdOrders    = 0
  _diag.cmdElections = 0
  _diag.errors       = 0
end

---------------------------------------------------------------- ON-SCREEN MESSAGE HELPER (IN-GAME)
local function showMsg(text, color)
  local s = tostring(text or "")
  local col = color or 0x55FF55
  if type(game) == "table" and type(game.display_message) == "function" then
    local ok = pcall(game.display_message, s, col)
    if ok then return true end
    ok = pcall(game.display_message, s)
    if ok then return true end
  end
  if type(display_message) == "function" then
    local ok = pcall(display_message, s, col)
    if ok then return true end
    ok = pcall(display_message, s)
    if ok then return true end
  end
  if type(game) == "table" and type(game.display_log_message) == "function" then
    local ok = pcall(game.display_log_message, s, col)
    if ok then return true end
    ok = pcall(game.display_log_message, s)
    if ok then return true end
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

---------------------------------------------------------------- AUTO-DETECT KICK & COMBAT ANIMS
local KICK_ANIMS      = {}
local THROW_ANIMS     = {}
local MELEE_ATK_ANIMS = {}
local kickAnimCount     = 0
local throwAnimCount    = 0
local meleeAtkAnimCount = 0

local MELEE_ATK_PREFIXES = {
  "^ready_slash",
  "^release_slash",
  "^ready_overswing",
  "^release_overswing",
  "^ready_thrust",
  "^release_thrust",
  "^ready_swing",
  "^release_swing",
  "^ready_spear",
  "^release_spear",
  "^ready_onehanded",
  "^release_onehanded",
  "^ready_twohanded",
  "^release_twohanded",
  "^ready_polearm",
  "^release_polearm",
  "^ready_bayonet",
  "^release_bayonet",
}

local function matchesAnyPrefix(name, prefixes)
  for i = 1, #prefixes do
    if name:find(prefixes[i]) then return true end
  end
  return false
end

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
        elseif name:find("^ready_javelin") or name:find("^release_javelin")
            or name:find("^ready_throw") or name:find("^release_throw")
            or name == "ready_stone" or name == "release_stone" then
          THROW_ANIMS[idx] = true
          throwAnimCount = throwAnimCount + 1
        elseif matchesAnyPrefix(name, MELEE_ATK_PREFIXES) then
          MELEE_ATK_ANIMS[idx] = true
          meleeAtkAnimCount = meleeAtkAnimCount + 1
        end
      end
    end
    f:close()
    safeLog(string.format(
      "[AI-ENH][BOOT] Anims loaded from actions.txt (kick=%d throw=%d meleeAtk=%d)",
      kickAnimCount, throwAnimCount, meleeAtkAnimCount
    ))
  else
    safeLog("[AI-ENH][WARN] actions.txt unreadable; kick dodge disabled & melee-toggled thrown check uses fallback")
  end
end

---------------------------------------------------------------- SHARED TROOP STAT HELPERS
local function getTroopAttr(troop, attrId)
  if not troop or troop < 0 then return 0 end
  if type(game.store_attribute_level) == "function" then
    local ok, val = pcall(game.store_attribute_level, 0, troop, attrId)
    if ok and type(val) == "number" then return val end
  end
  return 0
end

local function getTroopSkill(troop, skillId)
  if not troop or troop < 0 then return 0 end
  if type(game.store_skill_level) == "function" then
    local ok, val = pcall(game.store_skill_level, 0, troop, skillId)
    if ok and type(val) == "number" then return val end
  end
  return 0
end

-- Intelligence = attr index 2; Tactics = skill index 15 (Native/WSE2 standard)
local function getTroopINT(troop)
  local v = getTroopAttr(troop, 2)
  if v <= 0 then return 6 end
  return v
end

local function getTroopTactics(troop)
  return getTroopSkill(troop, 15)
end

local function getTroopLevel(troop)
  if not troop or troop < 0 then return 1 end
  if type(game.store_character_level) == "function" then
    local ok, val = pcall(game.store_character_level, 0, troop)
    if ok and type(val) == "number" then return val end
  end
  return 1
end

local function isHeroTroop(troop)
  if not troop or troop < 0 then return false end
  if type(game.troop_is_hero) == "function" then
    local ok, res = pcall(game.troop_is_hero, troop)
    if ok then return res == true or res == 1 end
  end
  return false
end

---------------------------------------------------------------- DYNAMIC STAT AUTO-CALIBRATOR (TROOPS + COMMANDER INT)
local calibrated = false
local calibLoggedOnce = false
local skillCache, heroCache = {}, {}
local function autoCalibrateStats(aliveAgents)
  if calibrated or #aliveAgents < 4 then return end
  local maxProf, maxLvl = 180, 35
  local maxInt = CFG.cmdIntRef or 30
  for _, a in ipairs(aliveAgents) do
    if game.agent_is_non_player(a) then
      local troop = game.agent_get_troop_id(0, a)
      if troop and troop >= 0 then
        if isHeroTroop(troop) then
          local intVal = getTroopINT(troop)
          if intVal > maxInt then maxInt = intVal end
        else
          local p1 = game.store_proficiency_level(0, troop, 0) or 0
          local p2 = game.store_proficiency_level(0, troop, 1) or 0
          local p3 = game.store_proficiency_level(0, troop, 2) or 0
          local lvl = getTroopLevel(troop)
          local topP = math.max(p1, p2, p3)
          if topP > maxProf then maxProf = topP end
          if lvl > maxLvl then maxLvl = lvl end
        end
      end
    end
  end

  local newProfRef   = math.max(CFG.profRef, math.floor(maxProf * 0.90))
  local newLvlRef    = math.max(CFG.levelRef, math.floor(maxLvl * 0.95))
  local newIntRef    = math.max(CFG.cmdIntRef, maxInt)

  local troopChanged = (newProfRef > CFG.profRef) or (newLvlRef > CFG.levelRef)
  local intChanged   = (newIntRef > CFG.cmdIntRef)

  if troopChanged then
    CFG.profRef           = newProfRef
    CFG.levelRef          = newLvlRef
    skillCache, heroCache = {}, {}
  end
  if intChanged then
    CFG.cmdIntRef = newIntRef
  end

  calibrated = true
  if (not calibLoggedOnce) or troopChanged or intChanged then
    calibLoggedOnce = true
    safeLog(string.format(
      "[AI-ENH][CALIB] profRef=%d levelRef=%d cmdIntRef=%d (sampleUnits=%d)",
      CFG.profRef, CFG.levelRef, CFG.cmdIntRef, #aliveAgents
    ))
  end
end

---------------------------------------------------------------- HELPERS & O(N) SPATIAL GRID
local function lerp(pair, s) return pair[1] + (pair[2] - pair[1]) * s end
local function lerpNum(lo, hi, s) return lo + (hi - lo) * s end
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
  if not troop or troop < 0 then return 0.5, false end
  local s = skillCache[troop]
  if s then return s, heroCache[troop] end
  local isHero = isHeroTroop(troop)
  if isHero then
    s = 0.85
  else
    local p1 = game.store_proficiency_level(0, troop, 0) or 0
    local p2 = game.store_proficiency_level(0, troop, 1) or 0
    local p3 = game.store_proficiency_level(0, troop, 2) or 0
    local lvl = getTroopLevel(troop)
    local prof = math.max(p1, p2, p3)
    s = clamp01(CFG.profWeight * clamp01(prof / CFG.profRef) + (1 - CFG.profWeight) * clamp01(lvl / CFG.levelRef))
  end
  skillCache[troop] = s
  heroCache[troop] = isHero
  return s, isHero
end

-- Check if current attack is ranged (bow=8, crossbow=9, thrown=10, pistol=16, musket=17)
-- For toggleable weapons (thrown, pistol, musket), inspects upper-body attack anim (channel 1)
-- so bots DO melee-block when toggled to melee mode (X).
local weaponTypeCache = {}
local function getWieldedWeaponType(a)
  if type(game.agent_get_wielded_item) ~= "function" then return nil end
  local okW, itm = pcall(game.agent_get_wielded_item, 0, a, 0)
  if not okW or type(itm) ~= "number" or itm < 0 then return nil end
  local cached = weaponTypeCache[itm]
  if cached ~= nil then return cached end
  local tp = -1
  if type(game.item_get_type) == "function" then
    local okT, res = pcall(game.item_get_type, 0, itm)
    if okT and type(res) == "number" then tp = res end
  end
  weaponTypeCache[itm] = tp
  return tp
end

local function isRangedAttack(a)
  local tp = getWieldedWeaponType(a)
  if not tp then return false end
  -- Bow (8) and crossbow (9) are always ranged
  if tp == 8 or tp == 9 then return true end
  -- Thrown (10), pistol (16), musket (17): can be toggled to melee (X)
  if tp == 10 or tp == 16 or tp == 17 then
    if meleeAtkAnimCount > 0 and type(game.agent_get_animation) == "function" then
      local okA, anim1 = pcall(game.agent_get_animation, 0, a, 1)
      if okA and anim1 then
        if THROW_ANIMS[anim1] then return true end
        if MELEE_ATK_ANIMS[anim1] then return false end
      end
    end
    return true
  end
  return false
end

local function isKicking(agent)
  if not isActiveAgent(agent) then return false end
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
  return isActiveAgent(a) and isHuman(a) and isAlive(a)
      and game.agent_is_non_player(a) and (game.agent_get_horse(0, a) or -1) < 0
end

local function isArcher(a)
  if not isActiveAgent(a) then return false end
  if type(game.agent_get_class) == "function" then
    local ok, cls = pcall(game.agent_get_class, 0, a)
    if ok and cls == 1 then return true end -- grc_archers = 1
  end
  return false
end

local function getMovementOrder(t, div)
  if type(game.team_get_movement_order) ~= "function" then return nil end
  local ok, ord = pcall(game.team_get_movement_order, 0, t, div)
  if ok and type(ord) == "number" then return ord end
  return nil
end

-- Order constants (Warband header_mission_templates.py standard)
local MORDR_HOLD         = (game.const and game.const.mordr_hold) or 0
local MORDR_FOLLOW       = (game.const and game.const.mordr_follow) or 1
local MORDR_CHARGE       = (game.const and game.const.mordr_charge) or 2
local MORDR_MOUNT        = (game.const and game.const.mordr_mount) or 3
local MORDR_DISMOUNT     = (game.const and game.const.mordr_dismount) or 4
local MORDR_ADVANCE      = (game.const and game.const.mordr_advance) or 5
local MORDR_FALL_BACK    = (game.const and game.const.mordr_fall_back) or 6
local MORDR_STAND_CLOSER = (game.const and game.const.mordr_stand_closer) or 7
local MORDR_SPREAD_OUT   = (game.const and game.const.mordr_spread_out) or 8
local MORDR_STAND_GROUND = (game.const and game.const.mordr_stand_ground) or 11
local MORDR_RETREAT      = (game.const and game.const.mordr_retreat) or 14

local function isDivisionCharging(t, div, spd)
  local ord = getMovementOrder(t, div)

  -- 1. Native & standard mods: explicit Charge order (F1 -> F3 = 2)
  if ord == MORDR_CHARGE then
    return true
  end

  -- 2. Viking Conquest, Perisno & FormAI/PBOD mods:
  -- Formation scripts disguise a Charge as STAND_GROUND (11) while sprinting into melee
  if ord == MORDR_STAND_GROUND and spd and spd >= 1.8 then
    return true
  end

  -- Strictly blocked for HOLD (0), FOLLOW (1), MOUNT (3), DISMOUNT (4), ADVANCE (5),
  -- FALL_BACK (6), STAND_CLOSER (7), SPREAD_OUT (8), and RETREAT (14)
  return false
end

local function getMissionTimerMs(fallbackNow)
  if type(game) == "table" and type(game.store_mission_timer_a_msec) == "function" then
    local ok, t = pcall(game.store_mission_timer_a_msec, 0)
    if ok and type(t) == "number" then return t end
  end
  if type(game) == "table" and type(game.store_mission_timer_a) == "function" then
    local ok, t = pcall(game.store_mission_timer_a, 0)
    if ok and type(t) == "number" then return t * 1000 end
  end
  return fallbackNow
end

local function getPlayerAgent()
  if type(game.get_player_agent_no) ~= "function" then return -1 end
  local ok, ret = pcall(game.get_player_agent_no, 0)
  if ok and type(ret) == "number" and ret >= 0 then
    return ret
  end
  if ok and type(game.reg) == "table" then
    local p = game.reg[0]
    if type(p) == "number" and p >= 0 then return p end
  end
  return -1
end

local function getPlayerTeam()
  local p = getPlayerAgent()
  if p >= 0 and isActiveAgent(p) then
    local ok, t = pcall(game.agent_get_team, 0, p)
    if ok and type(t) == "number" then return t end
  end
  return -1
end

local function isPlayerConscious()
  local p = getPlayerAgent()
  if p < 0 or not isActiveAgent(p) then return false end
  return isAlive(p)
end

-- Diagnostic probe for player agent / team detection
local _playerProbe = {
  logged = false,
  rawRet = nil,
  reg0   = nil,
  pAgent = -999,
  pTeam  = -999,
}

local function probePlayerState(teamMap, reason)
  local hasFn = (type(game.get_player_agent_no) == "function")
  local ok, rawRet = false, nil
  if hasFn then
    ok, rawRet = pcall(game.get_player_agent_no, 0)
  end
  local reg0    = (type(game.reg) == "table") and game.reg[0] or nil
  local pAgent  = getPlayerAgent()
  local pActive = (pAgent >= 0) and isActiveAgent(pAgent) or false
  local pTeam   = -1
  if pAgent >= 0 and pActive then
    local okT, t = pcall(game.agent_get_team, 0, pAgent)
    if okT and type(t) == "number" then pTeam = t end
  end

  local changed = (not _playerProbe.logged)
      or (_playerProbe.pAgent ~= pAgent)
      or (_playerProbe.pTeam ~= pTeam)
      or (_playerProbe.rawRet ~= rawRet)

  if not changed then return end

  _playerProbe.logged       = true
  _playerProbe.rawRet       = rawRet
  _playerProbe.reg0         = reg0
  _playerProbe.pAgent       = pAgent
  _playerProbe.pTeam        = pTeam

  local teamList, teamMatch = {}, false
  for tid in pairs(teamMap) do
    teamList[#teamList + 1] = tostring(tid)
    if tid == pTeam then teamMatch = true end
  end
  table.sort(teamList)

  safeLog(string.format(
    "[AI-ENH][PPROBE] reason=%s ok=%s rawRet=%s(%s) reg0=%s(%s) pAgent=%s active=%s pTeam=%d teams=[%s] match=%s",
    tostring(reason), tostring(ok),
    tostring(rawRet), type(rawRet),
    tostring(reg0), type(reg0),
    tostring(pAgent), tostring(pActive),
    pTeam, table.concat(teamList, ","), tostring(teamMatch)
  ))
end

---------------------------------------------------------------- AUTO TEAM RELATION CHECKER (WITH CACHE)
local teamRelationCache = {}

local function areTeamsEnemies(t1, t2)
  if t1 == nil or t2 == nil or t1 < 0 or t2 < 0 then return false end
  if t1 == t2 then return false end

  local key = (t1 < t2) and (t1 * 64 + t2) or (t2 * 64 + t1)
  local cached = teamRelationCache[key]
  if cached ~= nil then return cached end

  local enemy = true
  if type(game.teams_are_enemies) == "function" then
    local ok, res = pcall(game.teams_are_enemies, t1, t2)
    if ok then
      enemy = (res == true or res == 1)
    end
  end

  teamRelationCache[key] = enemy
  return enemy
end

local function isTeamAllied(t, playerTeam)
  if t == nil or t < 0 then return false end
  if playerTeam == nil or playerTeam < 0 then return false end
  if t == playerTeam then return true end
  return not areTeamsEnemies(t, playerTeam)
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
local missionAnnounced = false

-- Mission fingerprint for automatic reset when TI_BEFORE_MISSION_START is skipped
local _lastMissionTmpl = -1
local _lastMissionTime = -1
local _lastPlayerAgent = -1
local _fpMult          = nil

-- Commander BT per-team state
local cmdState         = {}

local function resetBattleState(reason)
  nudging           = {}
  dodges            = {}
  pendingBlk        = {}
  blockStart        = {}
  planState         = {}
  steering          = {}
  stuckSide         = {}
  lastMovingMs      = {}
  missionAnnounced  = false
  cmdState          = {}
  teamRelationCache = {}
  calibrated        = false -- Re-check each battle while keeping running-max CFG ceilings
  _fpMult           = nil
  _playerProbe      = { logged = false, rawRet = nil, reg0 = nil, pAgent = -999, pTeam = -999 }
  diagReset()
  if reason then
    safeLog("[AI-ENH][MISSION] AUTO-RESET reason=" .. tostring(reason))
  end
  return true
end

local function checkMissionTransition(tmpl, now)
  local curMissionTime = getMissionTimerMs(now)
  local pAgent = getPlayerAgent()
  local reason = nil

  if _lastMissionTmpl >= 0 and tmpl ~= _lastMissionTmpl then
    reason = string.format("template_changed(%d->%d)", _lastMissionTmpl, tmpl)
  elseif _lastMissionTime >= 0 and curMissionTime < _lastMissionTime then
    reason = string.format("timer_rewind(%d->%d)", _lastMissionTime, curMissionTime)
  elseif _lastPlayerAgent >= 0 and pAgent >= 0 and pAgent ~= _lastPlayerAgent then
    -- Body-sliding / troop swap on KO (e.g., 1257AD EE): keep battle state & commander handoff intact
    safeLog(string.format("[AI-ENH][MISSION] Player agent swapped mid-battle (%d->%d), keeping state",
      _lastPlayerAgent, pAgent))
  end

  if reason then
    resetBattleState(reason)
  end

  _lastMissionTmpl = tmpl
  _lastMissionTime = curMissionTime
  if pAgent >= 0 then
    _lastPlayerAgent = pAgent
  end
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

---------------------------------------------------------------- COMMANDER BT FORMATION SYSTEM
local ORDER_NAMES = {
  [0]  = "HOLD",
  [1]  = "FOLLOW",
  [2]  = "CHARGE",
  [3]  = "MOUNT",
  [4]  = "DISMOUNT",
  [5]  = "ADVANCE",
  [6]  = "FALL_BACK",
  [7]  = "STAND_CLOSER",
  [8]  = "SPREAD_OUT",
  [11] = "STAND_GROUND",
  [14] = "RETREAT",
}

local function getCommandScore(troop)
  local intVal = getTroopINT(troop)
  local tacVal = getTroopTactics(troop)
  local lvlVal = getTroopLevel(troop)
  -- Blend Tactics (0..10 scaled to ~0..30) + INT + tiny level tie-breaker
  local score = (tacVal * 3.0) * CFG.cmdStatTacticsWeight
      + intVal * CFG.cmdStatIntWeight
      + (lvlVal * 0.05)
  return score, intVal, tacVal
end

-- Attempt to distinguish faction Marshal (checks troop slot/global if exposed, otherwise false)
local function isTroopMarshal(troop)
  if not troop or troop < 0 then return false end
  if type(game.troop_slot_eq) == "function" then
    if type(game.store_troop_faction) == "function" and type(game.faction_slot_eq) == "function" then
      local okF, fac = pcall(game.store_troop_faction, 0, troop)
      if okF and type(fac) == "number" and fac >= 0 then
        local okM, isM = pcall(game.faction_slot_eq, fac, 11, troop)
        if okM and (isM == true or isM == 1) then return true end
      end
    end
  end
  return false
end

-- Distinguish player party companions (heroes currently in main party, NOT vassal lords leading their own party)
local function isPlayerPartyCompanion(troop)
  if not troop or troop < 0 or not isHeroTroop(troop) then return false end
  if type(game.party_count_members_of_type) == "function" then
    local ok, cnt = pcall(game.party_count_members_of_type, 0, 0, troop) -- p_main_party = 0
    if ok and type(cnt) == "number" and cnt > 0 then
      return true
    end
  end
  return false
end

-- Collect only divisions that actually contain living troops (avoids empty divs defaulting to mordr_hold=0)
local function getActiveDivisions(teamAgents)
  if type(teamAgents) ~= "table" or type(game.agent_get_division) ~= "function" then
    return { [0] = true, [1] = true, [2] = true }
  end
  if #teamAgents == 0 then return {} end
  local divs = {}
  local anyOk = false
  for i = 1, #teamAgents do
    local ok, d = pcall(game.agent_get_division, 0, teamAgents[i])
    if ok and type(d) == "number" and d >= 0 and d <= 8 then
      divs[d] = true
      anyOk = true
    end
  end
  if not anyOk then
    return { [0] = true, [1] = true, [2] = true }
  end
  return divs
end

local function isTeamHoldingFormation(t, teamAgents)
  local activeDivs = getActiveDivisions(teamAgents)
  local foundAny = false
  for div in pairs(activeDivs) do
    local ord = getMovementOrder(t, div)
    if ord ~= nil then
      foundAny = true
      if ord ~= MORDR_CHARGE then
        return true, ord
      end
    end
  end
  if not foundAny then return false, nil end
  return false, MORDR_CHARGE
end

local function getCommanderProfile(troop, isFallbackBot)
  local score, intVal, tacVal = getCommandScore(troop)
  -- Scale factor based strictly on clamped INT (0..1) relative to auto-calibrated cmdIntRef
  local intNorm = clamp01(intVal / CFG.cmdIntRef)
  if isFallbackBot then
    intNorm = math.min(intNorm, 0.30) -- Field sergeants remain slower/less accurate than real lords
  end
  local tickMs          = math.floor(lerpNum(CFG.cmdMaxTickMs, CFG.cmdMinTickMs, intNorm))
  local stalemateMs     = math.floor(lerpNum(CFG.cmdMaxStalemateMs, CFG.cmdMinStalemateMs, intNorm))
  local transferDelayMs = math.floor(lerpNum(CFG.cmdMaxTransferDelayMs, CFG.cmdMinTransferDelayMs, intNorm))
  local spotRadius      = lerpNum(CFG.cmdBaseSpotRadius, CFG.cmdMaxSpotRadius, intNorm)
  local noisePct        = lerpNum(0.30, 0.05, intNorm) -- Coarser estimate for lower INT
  return {
    score           = score,
    intVal          = intVal,
    tacVal          = tacVal,
    intNorm         = intNorm,
    tickMs          = tickMs,
    stalemateMs     = stalemateMs,
    transferDelayMs = transferDelayMs,
    spotRadius      = spotRadius,
    noisePct        = noisePct,
  }
end

local function getOrInitCmdState(t, now)
  local st = cmdState[t]
  if not st then
    st = {
      team               = t,
      commanderAgent     = -1,
      commanderTroop     = -1,
      commanderRole      = "NONE", -- MARSHAL | LORD | COMPANION | SERGEANT_BOT | PLAYER | CHARGE_YIELD
      profile            = nil,
      btState            = "INIT",
      sergeantUsed       = false, -- Guarantees non-hero fallback runs at most ONCE
      chargeIssued       = false, -- Guarantees final fallback order fires ONCE then yields
      yielded            = false,
      afterKoFormation   = false, -- True when player is KO'd and team has formation active
      lastEvalMs         = 0,
      transferUntilMs    = 0,
      lastInterventionMs = 0,
      lastEnemyCnt       = 0,
      lastMyCnt          = 0,
      lastCasualtyMs     = now,
      lastOrderIssued    = nil,
      lastOrderMs        = 0,
      lastLogBlackboard  = 0,
      agentHitSnap       = 0,
    }
    cmdState[t] = st
  end
  return st
end

local function clearScriptedPinsForTeam(teamId)
  if type(game.agent_clear_scripted_mode) ~= "function" then return end
  for ag in game.agentsIt() do
    local a = getAgentId(ag)
    if a and isActiveAgent(a, ag) and isHuman(a, ag) and isAlive(a, ag)
       and game.agent_is_non_player(a) and not nudging[a] and not dodges[a] then
      local t = game.agent_get_team(0, a)
      if t == teamId then
        game.agent_clear_scripted_mode(a)
        if type(game.agent_force_rethink) == "function" then
          game.agent_force_rethink(a)
        end
      end
    end
  end
end

local function issueTeamOrder(st, order, reason, now, minGap, teamAgents)
  if type(game.team_give_order) ~= "function" then return false end
  local activeDivs = getActiveDivisions(teamAgents)
  if game.set_show_messages then game.set_show_messages(0) end
  -- Only issue orders to divisions that actually have living troops
  for div in pairs(activeDivs) do
    if div == 1 then
      -- Keep archers (1) advancing when charging or when enemies are still beyond bow range (> 60m)
      if order == MORDR_CHARGE or (order == MORDR_ADVANCE and (minGap == nil or minGap > 60.0)) then
        pcall(game.team_give_order, st.team, 1, MORDR_ADVANCE)
      end
    else
      pcall(game.team_give_order, st.team, div, order)
    end
  end
  if game.set_show_messages then game.set_show_messages(1) end

  -- Clear leftover scripted formation pins (e.g., from PBOD) so troops actually move
  if order == MORDR_CHARGE or order == MORDR_ADVANCE then
    clearScriptedPinsForTeam(st.team)
  end

  st.lastOrderIssued    = order
  st.lastOrderMs        = now
  st.lastInterventionMs = now
  _diag.cmdOrders       = _diag.cmdOrders + 1
  cmdLog(string.format(
    "ORDER team=%d role=%s cmdAgent=%d -> %s(%d) reason=%s",
    st.team, st.commanderRole, st.commanderAgent,
    tostring(ORDER_NAMES[order] or order), order, reason
  ))
  return true
end

local function electCommander(st, teamAgents, isAllyTeam, isPlayerOwnTeam, now, reason)
  _diag.cmdElections = _diag.cmdElections + 1
  local playerAgent = getPlayerAgent()
  local playerAlive = isPlayerOwnTeam and isPlayerConscious()
  local playerScore = -1
  if playerAlive then
    local pTroop = game.agent_get_troop_id(0, playerAgent)
    playerScore = getCommandScore(pTroop)
    st.afterKoFormation = false
  end

  local marshals, lords, companions, bestBot = {}, {}, {}, nil
  local bestBotScore = -1

  for i = 1, #teamAgents do
    local a = teamAgents[i]
    if isActiveAgent(a) and game.agent_is_non_player(a) and isAlive(a) then
      local troop = game.agent_get_troop_id(0, a)
      local score, intVal, tacVal = getCommandScore(troop)
      if isHeroTroop(troop) then
        if isPlayerOwnTeam and isPlayerPartyCompanion(troop) then
          companions[#companions + 1] = { a = a, troop = troop, score = score, intVal = intVal, tacVal = tacVal }
        elseif isTroopMarshal(troop) then
          marshals[#marshals + 1] = { a = a, troop = troop, score = score, intVal = intVal, tacVal = tacVal }
        else
          lords[#lords + 1] = { a = a, troop = troop, score = score, intVal = intVal, tacVal = tacVal }
        end
      else
        if score > bestBotScore then
          bestBotScore = score
          bestBot = { a = a, troop = troop, score = score, intVal = intVal, tacVal = tacVal }
        end
      end
    end
  end

  local function sortDesc(list)
    table.sort(list, function(x, y) return x.score > y.score end)
  end
  sortDesc(marshals)
  sortDesc(lords)
  sortDesc(companions)

  local prevRole  = st.commanderRole
  local prevAgent = st.commanderAgent
  local chosen    = nil
  local role      = "NONE"

  if isPlayerOwnTeam then
    local holding, sampleOrd = isTeamHoldingFormation(st.team, teamAgents)
    if not playerAlive and CFG.cmdAfterKoUseAdvance and holding then
      st.afterKoFormation = true
    end

    -- 1. Marshal always leads first
    if #marshals > 0 then
      chosen = marshals[1]
      role   = "MARSHAL"
    -- 2. If player is conscious, only yield command to a lord with strictly higher stat than the player
    elseif playerAlive then
      if #lords > 0 and lords[1].score > playerScore then
        chosen = lords[1]
        role   = "LORD"
      else
        st.commanderAgent = playerAgent
        st.commanderTroop = game.agent_get_troop_id(0, playerAgent)
        st.commanderRole  = "PLAYER"
        st.profile        = nil
        st.btState        = "YIELD_PLAYER"
        st.yielded        = false
        cmdLog(string.format(
          "ELECT team=%d (%s) -> PLAYER (agent=%d pScore=%.2f, no Marshal/higher lord) prev=%s(%d)",
          st.team, reason, playerAgent, playerScore, prevRole, prevAgent
        ))
        return
      end
    -- 3. Player is unconscious: highest-stat lord -> party companion -> sergeant bot (if formation held, once) -> fallback
    else
      if #lords > 0 then
        chosen = lords[1]
        role   = "LORD"
      elseif #companions > 0 then
        chosen = companions[1]
        role   = "COMPANION"
      else
        if holding and not st.sergeantUsed and bestBot then
          st.sergeantUsed = true
          chosen          = bestBot
          role            = "SERGEANT_BOT"
          cmdLog(string.format(
            "ELECT team=%d (%s) player UNCONSCIOUS, formation maintained (ord=%s) -> promoting SERGEANT_BOT once",
            st.team, reason, tostring(sampleOrd)
          ))
        else
          local fallbackOrd = st.afterKoFormation and MORDR_ADVANCE or MORDR_CHARGE
          st.commanderAgent = -1
          st.commanderTroop = -1
          st.commanderRole  = "CHARGE_YIELD"
          st.profile        = nil
          st.btState        = st.afterKoFormation and "ADVANCE_FALLBACK" or "CHARGE_FALLBACK"
          st.yielded        = true
          if not st.chargeIssued then
            st.chargeIssued = true
            issueTeamOrder(st, fallbackOrd,
              holding and "no_commanders_sergeant_spent" or "player_ko_no_formation", now, nil, teamAgents)
          end
          cmdLog(string.format(
            "ELECT team=%d (%s) -> %s (holding=%s sergeantUsed=%s afterKoFormation=%s)",
            st.team, reason, st.btState, tostring(holding), tostring(st.sergeantUsed), tostring(st.afterKoFormation)
          ))
          return
        end
      end
    end
  else
    -- Joined allied lord team or enemy team: Marshal -> highest-stat lord -> highest-stat bot (once) -> CHARGE
    if #marshals > 0 then
      chosen = marshals[1]
      role   = "MARSHAL"
    elseif #lords > 0 then
      chosen = lords[1]
      role   = "LORD"
    elseif not st.sergeantUsed and bestBot then
      st.sergeantUsed = true
      chosen          = bestBot
      role            = "SERGEANT_BOT"
    else
      st.commanderAgent = -1
      st.commanderTroop = -1
      st.commanderRole  = "CHARGE_YIELD"
      st.profile        = nil
      st.btState        = "CHARGE_FALLBACK"
      st.yielded        = true
      if not st.chargeIssued then
        st.chargeIssued = true
        issueTeamOrder(st, MORDR_CHARGE,
          isAllyTeam and "ally_no_commanders_sergeant_spent" or "enemy_no_commanders_sergeant_spent", now, nil, teamAgents)
      end
      cmdLog(string.format(
        "ELECT team=%d (%s) %s -> CHARGE_YIELD (sergeantUsed=%s)",
        st.team, reason, isAllyTeam and "ALLY" or "ENEMY", tostring(st.sergeantUsed)
      ))
      return
    end
  end

  if chosen then
    local prof        = getCommanderProfile(chosen.troop, role == "SERGEANT_BOT")
    st.commanderAgent = chosen.a
    st.commanderTroop = chosen.troop
    st.commanderRole  = role
    st.profile        = prof
    st.yielded        = false
    st.btState        = "ACTIVE"
    if prevRole ~= "NONE" and prevAgent ~= chosen.a then
      st.transferUntilMs = now + prof.transferDelayMs
      st.btState = "TRANSFER_DELAY"
    else
      st.transferUntilMs = 0
    end
    cmdLog(string.format(
      "ELECT team=%d (%s) side=%s -> %s agent=%d troop=%d score=%.2f INT=%d/%d TAC=%d | tick=%dms stalemate=%dms xferDelay=%dms spot=%.1fm noise=+/-%.0f%% afterKoForm=%s prev=%s(%d)",
      st.team, reason, isAllyTeam and "ALLY" or "ENEMY",
      role, chosen.a, chosen.troop, prof.score, prof.intVal, CFG.cmdIntRef, prof.tacVal,
      prof.tickMs, prof.stalemateMs, prof.transferDelayMs, prof.spotRadius, prof.noisePct * 100,
      tostring(st.afterKoFormation), prevRole, prevAgent
    ))
  end
end

local function buildBlackboard(st, myAgents, enemyAgents, pos, now)
  local prof = st.profile
  local cmdPos = pos[st.commanderAgent]
  if not cmdPos then return nil end

  local cx, cy = cmdPos[1], cmdPos[2]
  local spotSq = prof.spotRadius * prof.spotRadius
  local visibleEnemies = 0
  local minGapSq = math.huge
  local sumEX, sumEY = 0, 0
  local meleeContact = false
  local enemyRangedNear = 0

  for i = 1, #enemyAgents do
    local e = enemyAgents[i]
    local ep = pos[e]
    if ep then
      local dx, dy = ep[1] - cx, ep[2] - cy
      local dSq = dx * dx + dy * dy
      if dSq <= spotSq then
        visibleEnemies = visibleEnemies + 1
        sumEX = sumEX + ep[1]
        sumEY = sumEY + ep[2]
        if dSq < minGapSq then minGapSq = dSq end
        if isArcher(e) then enemyRangedNear = enemyRangedNear + 1 end
      end
      if dSq <= 64.0 then
        meleeContact = true
      end
    end
  end

  -- Also check if any friendly unit is directly in melee contact
  if not meleeContact then
    for i = 1, #myAgents do
      local a = myAgents[i]
      local t = game.agent_ai_get_look_target(0, a)
      if t and t >= 0 and pos[t] and pos[a] then
        local dx, dy = pos[a][1] - pos[t][1], pos[a][2] - pos[t][2]
        if (dx * dx + dy * dy) <= 64.0 then
          meleeContact = true
          break
        end
      end
    end
  end

  -- Apply non-omniscient noise bucket based on commander INT
  local noiseFactor = 1.0 + (math.random() * 2 - 1) * prof.noisePct
  local estEnemies = math.floor(visibleEnemies * noiseFactor + 0.5)
  local minGap = (minGapSq < math.huge) and math.sqrt(minGapSq) or 999.0

  -- Track casualties to detect real stalemate vs active fighting
  local curMyCnt = #myAgents
  local curEnCnt = #enemyAgents
  if st.lastMyCnt > 0 and (curMyCnt < st.lastMyCnt or curEnCnt < st.lastEnemyCnt) then
    st.lastCasualtyMs = now
  end
  if meleeContact then
    st.lastCasualtyMs = now
  end
  st.lastMyCnt              = curMyCnt
  st.lastEnemyCnt           = curEnCnt

  local stalemateSec        = (now - st.lastCasualtyMs) / 1000.0
  local underRangedPressure = (enemyRangedNear >= 3 and minGap > CFG.cmdMeleeCloseDist and stalemateSec >= 8.0)

  return {
    visibleEnemies      = visibleEnemies,
    estEnemies          = estEnemies,
    myCount             = curMyCnt,
    minGap              = minGap,
    meleeContact        = meleeContact,
    stalemateMs         = now - st.lastCasualtyMs,
    underRangedPressure = underRangedPressure,
    enemyRangedNear     = enemyRangedNear,
  }
end

local function setBtState(st, newState, detail)
  if st.btState ~= newState then
    local old = st.btState
    st.btState = newState
    cmdLog(string.format(
      "BT team=%d role=%s state: %s -> %s%s",
      st.team, st.commanderRole, old, newState, detail and (" (" .. detail .. ")") or ""
    ))
  end
end

local function updateCommanderBT(tmpl, alive, pos, team, now)
  if not CFG.cmdEnabled or not checkFieldMission(tmpl) then return end
  if type(game.team_give_order) ~= "function" then return end

  local byTeam = {}
  for i = 1, #alive do
    local a = alive[i]
    local t = team[a]
    if t ~= nil then
      local list = byTeam[t]
      if not list then
        list = {}
        byTeam[t] = list
      end
      list[#list + 1] = a
    end
  end

  local teamIds = {}
  for t in pairs(byTeam) do teamIds[#teamIds + 1] = t end
  if #teamIds < 2 then return end

  local playerTeam = getPlayerTeam()

  for _, t in ipairs(teamIds) do
    local st = getOrInitCmdState(t, now)
    local isPlayerOwnTeam = (playerTeam >= 0 and t == playerTeam)
    local isAllyTeam = isTeamAllied(t, playerTeam)
    local myAgents = byTeam[t]
    local enemyAgents = {}
    for _, ot in ipairs(teamIds) do
      if areTeamsEnemies(t, ot) then
        local ol = byTeam[ot]
        for i = 1, #ol do enemyAgents[#enemyAgents + 1] = ol[i] end
      end
    end

    -- Skip yielded teams (already issued final fallback)
    if st.yielded and st.commanderRole == "CHARGE_YIELD" then
      -- Do nothing; respect engine / FormAI / PBOD
    else
      -- Re-elect if no commander yet, or if current commander died/went invalid,
      -- or if player regained/lost consciousness while ally side was assigned
      local needElection = false
      local electReason = ""

      if st.commanderRole == "NONE" then
        needElection = true
        electReason = "initial"
      elseif st.commanderRole == "PLAYER" then
        if not isPlayerConscious() then
          needElection = true
          electReason = "player_unconscious"
        end
      elseif st.commanderAgent < 0 or not isActiveAgent(st.commanderAgent) or not isAlive(st.commanderAgent) then
        -- Self-heal stale commander ID immediately
        st.commanderAgent = -1
        st.commanderTroop = -1
        needElection = true
        electReason = "commander_down"
      end

      if needElection then
        electCommander(st, myAgents, isAllyTeam, isPlayerOwnTeam, now, electReason)
      end

      -- Keep post-KO formation flag updated if PBOD activates formation after KO
      if isPlayerOwnTeam and (not isPlayerConscious()) and CFG.cmdAfterKoUseAdvance then
        if isTeamHoldingFormation(st.team, myAgents) then
          st.afterKoFormation = true
        end
      end

      -- If commander is active AI (not player and not yielded), run INT-paced BT
      if st.profile and st.commanderRole ~= "PLAYER" and not st.yielded then
        if now < st.transferUntilMs then
          setBtState(st, "TRANSFER_DELAY",
            string.format("remaining=%.1fs", (st.transferUntilMs - now) / 1000.0))
        elseif (now - st.lastEvalMs) >= st.profile.tickMs then
          st.lastEvalMs = now
          _diag.cmdEvals = _diag.cmdEvals + 1

          local bb = buildBlackboard(st, myAgents, enemyAgents, pos, now)
          if bb then
            if (now - st.lastLogBlackboard) >= 10000 then
              st.lastLogBlackboard = now
              cmdLog(string.format(
                "BB team=%d role=%s int=%d/%d | visEn=%d(est=%d) my=%d gap=%.1fm melee=%s stalemate=%.1fs rangedNear=%d afterKoForm=%s",
                st.team, st.commanderRole, st.profile.intVal, CFG.cmdIntRef,
                bb.visibleEnemies, bb.estEnemies, bb.myCount,
                bb.minGap, tostring(bb.meleeContact), bb.stalemateMs / 1000.0,
                bb.enemyRangedNear, tostring(st.afterKoFormation)
              ))
            end

            local cdMs = st.afterKoFormation
                and math.min(CFG.cmdInterventionCdMs, CFG.cmdAdvanceStepMs)
                or CFG.cmdInterventionCdMs
            local canIntervene = (now - st.lastInterventionMs) >= cdMs

            -- Selector BT (High -> Low priority)
            if bb.meleeContact then
              setBtState(st, "ENGAGED", "melee contact active")
            elseif bb.visibleEnemies > 0 and bb.minGap <= CFG.cmdMeleeCloseDist then
              if st.afterKoFormation then
                setBtState(st, "ADVANCE_FORMATION", string.format("gap=%.1fm (respecting formation)", bb.minGap))
                if canIntervene then
                  issueTeamOrder(st, MORDR_ADVANCE, string.format("formation_advance_gap=%.1fm", bb.minGap), now, bb.minGap, myAgents)
                end
              elseif canIntervene then
                setBtState(st, "CLOSE_CHARGE", string.format("gap=%.1fm", bb.minGap))
                issueTeamOrder(st, MORDR_CHARGE, string.format("enemy_close_gap=%.1fm", bb.minGap), now, bb.minGap, myAgents)
              end
            elseif bb.visibleEnemies > 0 and canIntervene and bb.underRangedPressure then
              setBtState(st, "COUNTER_RANGED", string.format("rangedNear=%d gap=%.1fm", bb.enemyRangedNear, bb.minGap))
              issueTeamOrder(st, MORDR_ADVANCE, "under_ranged_pressure", now, bb.minGap, myAgents)
            elseif bb.stalemateMs >= st.profile.stalemateMs then
              if st.afterKoFormation then
                setBtState(st, "ADVANCE_FORMATION",
                  string.format("stale=%.1fs >= %.1fs vis=%d (respecting formation)",
                    bb.stalemateMs / 1000.0, st.profile.stalemateMs / 1000.0, bb.visibleEnemies))
                if canIntervene then
                  issueTeamOrder(st, MORDR_ADVANCE,
                    string.format("formation_stalemate_%.1fs_gap_%.1fm", bb.stalemateMs / 1000.0, bb.minGap),
                    now, bb.minGap, myAgents)
                end
              elseif canIntervene then
                local ord = (bb.visibleEnemies > 0 and bb.minGap <= 48.0) and MORDR_CHARGE or MORDR_ADVANCE
                setBtState(st, "BREAK_STALEMATE",
                  string.format("stale=%.1fs >= %.1fs vis=%d",
                    bb.stalemateMs / 1000.0, st.profile.stalemateMs / 1000.0, bb.visibleEnemies))
                issueTeamOrder(st, ord,
                  string.format("stalemate_%.1fs_gap_%.1fm", bb.stalemateMs / 1000.0, bb.minGap),
                  now, bb.minGap, myAgents)
              end
            elseif bb.visibleEnemies == 0 then
              setBtState(st, "NO_VISUAL", "yielding to formation mod")
            else
              setBtState(st, "YIELD_FORMATION", "letting formation mod hold")
            end
          end
        end
      end
    end
  end
end

---------------------------------------------------------------- OPEN-FIELD STEERING
local function writePosXY(regIdx, wx, wy)
  -- 1. Try direct meter write first (immune to set_fixed_point_multiplier)
  local p = game.preg[regIdx]
  if p ~= nil and p.o ~= nil then
    p.o.x = wx
    p.o.y = wy
    game.preg[regIdx] = p
    local chk = game.preg[regIdx].o
    if math.abs(chk.x - wx) <= 0.1 and math.abs(chk.y - wy) <= 0.1 then
      return chk
    end
  end

  -- 2. Fallback: position_set_x/y with auto-detected fixed-point multiplier
  if type(game.position_set_x) == "function" and type(game.position_set_y) == "function" then
    if not _fpMult then
      game.position_set_x(regIdx, 10000)
      local probe = game.preg[regIdx].o.x
      if probe and probe > 0.001 then
        _fpMult = math.floor(10000 / probe + 0.5)
      else
        _fpMult = 100
      end
      safeLog("[AI-ENH][BOOT] Auto-detected fixed_point_multiplier=" .. tostring(_fpMult))
    end
    game.position_set_x(regIdx, math.floor(wx * _fpMult))
    game.position_set_y(regIdx, math.floor(wy * _fpMult))
    return game.preg[regIdx].o
  end

  return game.preg[regIdx].o
end

local function updateFieldSteering(tmpl, alive, pos, team, grid, now)
  if not CFG.steerEnabled or not checkFieldMission(tmpl) then return end
  local sepDistSq = CFG.allySepDist * CFG.allySepDist
  local playerTeam = getPlayerTeam()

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
      local tTeam = team[a]
      local div = (type(game.agent_get_division) == "function") and game.agent_get_division(0, a) or -1
      local ord = getMovementOrder(tTeam, div)
      game.agent_get_speed(1, a)
      local spd = math.sqrt((game.preg[1].o.x) ^ 2 + (game.preg[1].o.y) ^ 2)
      local isChg = isDivisionCharging(tTeam, div, spd)
      diagEvent(
        "steer_gate_" .. tostring(tTeam) .. "_" .. tostring(div),
        string.format(
          "STEER_GATE team=%s pTeam=%s div=%s ord=%s isCharge=%s isArch=%s hasDivFn=%s",
          tostring(tTeam), tostring(playerTeam), tostring(div),
          tostring(ord), tostring(isChg), tostring(isArcher(a)),
          tostring(type(game.agent_get_division) == "function")
        )
      )
      -- Never steer archers or override non-charging player/formation divisions
      if isArcher(a) or not isChg then
        lastMovingMs[a] = nil
        stuckSide[a]    = nil
      else
        local t = game.agent_ai_get_look_target(0, a)
        if t and t >= 0 and pos[t] and areTeamsEnemies(tTeam, team[t]) then
          local ax, ay = pos[a][1], pos[a][2]
          local dx, dy = pos[t][1] - ax, pos[t][2] - ay
          local d = math.sqrt(dx * dx + dy * dy)
          if d > CFG.steerMinDist and d < CFG.steerMaxDist then
            local isMoving = (spd >= CFG.unstuckSpeed)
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
                  if other ~= a and not areTeamsEnemies(tTeam, team[other]) then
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
                local chk = writePosXY(2, wx, wy)
                if math.abs(chk.x - wx) > 0.1 or math.abs(chk.y - wy) > 0.1 then
                  _diag.steerBad = _diag.steerBad + 1
                  diagEvent("steer_bad",
                    string.format("STEER register write FAILED: wanted (%.1f,%.1f) got (%.1f,%.1f)", wx, wy, chk.x, chk.y))
                end
                _diag.steers = _diag.steers + 1
                if CFG.debug_messages and _diag.steerSamples < 6 then
                  _diag.steerSamples = _diag.steerSamples + 1
                  safeLog(string.format(
                    "[AI-ENH][STEER] agent=%d at=(%.1f,%.1f) dest=(%.1f,%.1f) enemy=(%.1f,%.1f) enemyDist=%.1f",
                    a, ax, ay, wx, wy, pos[t][1], pos[t][2], d))
                end
                game.agent_set_scripted_destination(a, 2, 1, 0)
                steering[a] = now + 450
              end
            else
              stuckSide[a] = nil
            end
          else
            lastMovingMs[a] = nil
            stuckSide[a]    = nil
          end
        end
      end
    end
  end
end

---------------------------------------------------------------- UTILITY AI & ACTION PLANNER
local function evaluateUtilityAndPlan(a, target, dist, nearbyEnemies, now)
  if not isAlarmed(a) then return end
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

---------------------------------------------------------------- COMBAT BEHAVIOR TREE (FAST TICK 0.05s)
local function onFastTick(tmpl)
  if not CFG.enabled or isPeacefulMission(tmpl) then return true end
  local now = getTime()
  checkMissionTransition(tmpl, now)
  _diag.fastTicks = _diag.fastTicks + 1
  for a, dInfo in pairs(dodges) do
    local aliveNow = isActiveAgent(a) and isAlive(a)
    local stopNow = (not aliveNow) or (now >= dInfo.expire)
    if not stopNow and dInfo.sx and dInfo.sy then
      game.agent_get_position(1, a)
      local cur = game.preg[1].o
      local dx, dy = cur.x - dInfo.sx, cur.y - dInfo.sy
      if (dx * dx + dy * dy) >= 0.42 or (dInfo.isKickDodge and dInfo.target and not isKicking(dInfo.target)) then
        stopNow = true
      end
    end
    if stopNow then
      if aliveNow and not nudging[a] then
        game.agent_clear_scripted_mode(a)
        game.agent_force_rethink(a)
      end
      dodges[a] = nil
    end
  end
  for ag in game.agentsIt() do
    local a = getAgentId(ag)
    if a and isActiveAgent(a, ag) and isHuman(a, ag) and isAlive(a, ag) and (game.agent_get_horse(0, a) or -1) < 0 then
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
      if not e and (atk == 1 or atk == 2) and not aLocked and not isRangedAttack(a) then
        local def = game.agent_ai_get_look_target(0, a)
        local stD = def and planState[def]
        local dLocked = stD and stD.plan[1] and stD.plan[1].act == "KickLock"
        if def and def >= 0 and isFootBot(def) and not nudging[def] and not dodges[def] and not dLocked then
          if areTeamsEnemies(game.agent_get_team(0, a), game.agent_get_team(0, def)) then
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
        if target and target >= 0 and isActiveAgent(target) and isHuman(target) and isAlive(target) then
          if areTeamsEnemies(game.agent_get_team(0, a), game.agent_get_team(0, target)) then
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
                local kicked = false
                if dist <= CFG.kickReach and atk ~= 2 and atk ~= 3 then
                  game.agent_set_defend_action(a, -2, 0)
                  game.agent_set_attack_action(a, -2, 0)
                  if type(game.agent_kick) == "function" then
                    local ok, err = pcall(game.agent_kick, a)
                    if ok then
                      kicked = true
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
                if kicked then
                  table.remove(stA.plan, 1)
                else
                  stA.plan = {}
                end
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
  checkMissionTransition(tmpl, now)
  _diag.tacTicks = _diag.tacTicks + 1

  -- all* includes mounted units (for Commander BT, stat calibration & player probe)
  -- foot-only pos/team/alive is used for combat steering, gang-up & Utility AI
  local allPos, allTeam, allAlive = {}, {}, {}
  local pos, team, alive = {}, {}, {}

  if CFG.debug_messages and _diag.tacTicks == 5 then
    local cnt = 0
    for ag in game.agentsIt() do
      cnt = cnt + 1
      if cnt == 1 then
        local a = getAgentId(ag)
        safeLog(string.format(
          "[AI-ENH][PROBE] type=%s id=%s active=%s human=%s alive=%s horse=%s",
          type(ag),
          tostring(a),
          tostring(a and isActiveAgent(a, ag)),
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
    if a and isActiveAgent(a, ag) and isHuman(a, ag) and isAlive(a, ag) then
      game.agent_get_position(1, a)
      local o = game.preg[1].o
      local p = { o.x, o.y }
      local t = game.agent_get_team(0, a)
      allPos[a] = p
      allTeam[a] = t
      allAlive[#allAlive + 1] = a
      if (game.agent_get_horse(0, a) or -1) < 0 then
        pos[a] = p
        team[a] = t
        alive[#alive + 1] = a
      end
    end
  end

  _diag.aliveBots = #allAlive
  if #allAlive == 0 then return true end

  local teamMap = {}
  for _, a in ipairs(allAlive) do
    if allTeam[a] ~= nil then teamMap[allTeam[a]] = true end
  end
  probePlayerState(teamMap, (_diag.tacTicks == 1) and "first_tac_tick" or "change")

  if not calibrated then autoCalibrateStats(allAlive) end
  updateCommanderBT(tmpl, allAlive, allPos, allTeam, now)

  if #alive == 0 then return true end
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
    if t and t >= 0 and pos[t] and areTeamsEnemies(team[a], team[t]) then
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
            if areTeamsEnemies(team[a], team[candidate]) and candidate ~= t then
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
      if t and t >= 0 and pos[t] and areTeamsEnemies(team[a], team[t]) then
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
    _lastMissionTmpl = i
    _lastMissionTime = -1
    _lastPlayerAgent = -1
    return safeRun("resetBattleState", resetBattleState, "before_mission_start")
  end)
  game.addTrigger(i, 0, 0, 0, function()
    if not missionAnnounced then
      missionAnnounced = true
      local tName = tostring(getMissionTemplateName(i) or "unknown")
      safeLog(string.format(
        "[AI-ENH][MISSION] START tmpl=%d name=%s field=%s peaceful=%s enabled=%s cmdBT=%s",
        i, tName, tostring(checkFieldMission(i)), tostring(isPeacefulMission(i)),
        tostring(CFG.enabled), tostring(CFG.cmdEnabled)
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
  "[AI-ENH][BOOT] Loaded mod=%s templates=%d enabled=%s debug=%s kick=%s feint=%s sDodge=%s steer=%s cmdBT=%s cmdLog=%s",
  tostring(MOD_NAME), numTemplates,
  tostring(CFG.enabled), tostring(CFG.debug_messages),
  tostring(CFG.enableKick), tostring(CFG.enableFeint), tostring(CFG.enableSideDodge),
  tostring(CFG.steerEnabled), tostring(CFG.cmdEnabled), tostring(CFG.cmdVerboseLog)
))
safeLog(string.format(
  "[AI-ENH][BOOT] APIs agentsIt=%s kick=%s order=%s getOrd=%s teamsEnemy=%s setDest=%s setDef=%s setAtk=%s clearMode=%s rethink=%s posSetX=%s itemType=%s msg=%s",
  type(game.agentsIt), type(game.agent_kick), type(game.team_give_order),
  type(game.team_get_movement_order), type(game.teams_are_enemies),
  type(game.agent_set_scripted_destination),
  type(game.agent_set_defend_action), type(game.agent_set_attack_action),
  type(game.agent_clear_scripted_mode), type(game.agent_force_rethink),
  type(game.position_set_x), type(game.item_get_type),
  type(game.display_message)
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
  pcall(game.display_message, "AI Enhancement: Loaded (V 1.1.0)", 0x55FF55)
end