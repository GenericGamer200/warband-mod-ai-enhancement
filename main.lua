-- AI Enhancement: Utility AI + Action Sequences + Behavior Tree + Gang-Up Limiter
--                 + O(N) Spatial Grid + Anti-Standoff Watchdog + Modern Native Popup GUI
-- Portable drop-in build for WSE2 (recommended: latest WSE2 with agent_kick support)
-- Updated: WSE2 lua\-rooted path handling + safe pcall fallback + muted watchdog orders

local CFG = {
  -- Trigger intervals
  fastTick        = 0.05, -- 20 Hz: BT reflexes (block, kick dodge, action-sequence execution)
  tacticalTick    = 0.20, -- 5 Hz: Gang-up limiter + Utility AI + steering + standoff watchdog

  -- 0. Elite threshold for feints & sidestep dodges
  eliteMinSkill   = 0.40,

  -- 1. Gang-up limiter
  reach           = 3.5,
  cap             = 3,
  searchDist      = 10.0,
  nudgeMs         = 800,

  -- 2. Troop stats -> skill (0.0 .. 1.0) — dynamically auto-calibrated on first battle
  profRef         = 200,
  levelRef        = 40,
  profWeight      = 0.75,

  -- 3. Behavior Tree Defense (block scaling + Kick Avoidance)
  blockReach      = 2.6,
  blockMs         = 400,
  reactChance     = { 0.80, 0.97 },
  reactMs         = { 260, 100 },
  dirAccuracy     = { 0.96, 0.98 },
  jitter          = 0.15,
  kickDodgeDist   = 1.65,
  kickDodgeMs     = 350,

  -- 4. Utility AI Offense (explicit booleans + real cooldowns)
  enableKick      = true,
  enableFeint     = true,
  enableSideDodge = true,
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
  steerMinDist    = 4.5,
  steerMaxDist    = 35.0,
  allySepDist     = 2.2,
  unstuckSpeed    = 0.6,
  advanceGraceMs  = 1800, -- only trigger unstuck sidestep if bot was moving/closing recently

  -- 6. Anti-Standoff Watchdog (breaks FormAI/PBOD endless stand bug via team orders)
  antiStandoff    = true,
  standoffSec     = 18,   -- seconds with no casualties before breaking stalemate
  standoffMinDist = 12.0, -- closer than this -> issue Charge
  standoffMaxDist = 75.0, -- only intervene when armies are within engagement range
}

math.randomseed(math.floor(getTime()))

local function clamp01(x)
  if x < 0 then return 0 elseif x > 1 then return 1 end
  return x
end

---------------------------------------------------------------- UNIVERSAL AUTO-DETECT MOD DATA
local src = debug.getinfo(1, "S").source or ""
src = src:gsub("^@", ""):gsub("\\", "/")

local MOD_PATH = ""
local MOD_NAME = ""
local patterns = {
  "^(.-)/lua/[^/]+$",  -- .../ModuleName/lua/main.lua
  "^(.-)/Lua/[^/]+$",
  "^(.-)/[^/]+%.lua$", -- fallback if script is not inside /lua/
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

  -- 0. WSE2 roots Lua paths inside <Module>/lua/
  local luaStripped = relPath:match("^lua/(.+)$")
  if luaStripped then
    add(luaStripped)
  else
    add("../" .. relPath)
    add("..\\" .. relPath:gsub("/", "\\"))
  end

  -- 1. Already resolved base path
  if RESOLVED_MOD_PATH ~= "" then
    if RESOLVED_MOD_PATH == ".." then
      add("../" .. relPath)
      add("..\\" .. relPath:gsub("/", "\\"))
    else
      add(RESOLVED_MOD_PATH .. "/" .. relPath)
      add((RESOLVED_MOD_PATH .. "/" .. relPath):gsub("/", "\\"))
    end
  end

  -- 2. Known absolute Steam locations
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

  -- 3. Relative / working-directory candidates
  local relBases = {
    MOD_PATH,
    "Modules/" .. MOD_NAME,
    "./Modules/" .. MOD_NAME,
    "../Modules/" .. MOD_NAME,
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
      if normalized == "../" .. relPath then
        if RESOLVED_MOD_PATH == "" then
          RESOLVED_MOD_PATH = ".."
          log_rgl("[AI-ENH] Auto-resolved module path: .. (relative to lua/)")
        end
      else
        local base = normalized:sub(1, -(#relPath + 2))
        if base ~= "" and base ~= RESOLVED_MOD_PATH then
          RESOLVED_MOD_PATH = base
          log_rgl("[AI-ENH] Auto-resolved module path: " .. RESOLVED_MOD_PATH)
        end
      end
      return f, p
    end
    if err then lastErr = err end
    tried[#tried + 1] = tostring(p) .. " => " .. tostring(err)
  end
  if not loggedOpenFail[relPath .. ":" .. mode] then
    loggedOpenFail[relPath .. ":" .. mode] = true
    log_rgl(string.format("[AI-ENH] Failed '%s' (%s). First errors:", relPath, mode))
    for i = 1, math.min(6, #tried) do
      log_rgl("[AI-ENH]   " .. tried[i])
    end
  end
  return nil, lastErr
end

---------------------------------------------------------------- FILE READER CHECK (kept for diagnostics)
do
  local function testRead(label, fn)
    local ok, res, err = pcall(fn)
    if ok and res then
      log_rgl(string.format("[AI-ENH-TEST] PASS %-28s => %s", label, tostring(res)))
    else
      log_rgl(string.format("[AI-ENH-TEST] FAIL %-28s => ok=%s res=%s err=%s",
        label, tostring(ok), tostring(res), tostring(err)))
    end
  end

  local srcInfo = debug.getinfo(1, "S").source
  log_rgl("[AI-ENH-TEST] source=" .. tostring(srcInfo))
  log_rgl("[AI-ENH-TEST] io.open=" .. tostring(io and io.open) .. " loadfile=" .. tostring(loadfile))

  local targets = {
    "main.lua",
    "../presentations.txt",
    "..\\presentations.txt",
  }

  for _, p in ipairs(targets) do
    testRead("io.open " .. p, function()
      local f, err = io.open(p, "r")
      if not f then return nil, err end
      local line = f:read("*l")
      f:close()
      return "first_line=" .. tostring(line)
    end)
  end

  testRead("loadfile ai_user_cfg.lua", function()
    local fn, err = loadfile("ai_user_cfg.lua")
    if not fn then return nil, err end
    return "loaded"
  end)
end

-- Probe immediately so RESOLVED_MOD_PATH is locked if ../ works
do
  local probe = openModFile("presentations.txt", "r")
  if probe then
    probe:close()
    log_rgl("[AI-ENH] Module path verified: " .. RESOLVED_MOD_PATH)
  else
    log_rgl("[AI-ENH] Direct .txt read unavailable. MOD_NAME=" .. MOD_NAME .. "  MOD_PATH=" .. tostring(MOD_PATH))
  end
end

-- 2. Load saved player config (no lua/ prefix — WSE2 already roots loadfile inside lua/)
local USER_CFG_PATH = "ai_user_cfg.lua"
do
  local loader = loadfile("ai_user_cfg.lua")
  if not loader then
    for _, p in ipairs(getCandidatePaths("lua/ai_user_cfg.lua")) do
      local fn = loadfile(p)
      if fn then
        loader = fn
        USER_CFG_PATH = p
        break
      end
    end
  end
  if loader then
    local ok, saved = pcall(loader)
    if ok and type(saved) == "table" then
      for k, v in pairs(saved) do
        if CFG[k] ~= nil then CFG[k] = v end
      end
      if saved.enableKick == nil and saved.kickCooldownMs and saved.kickCooldownMs >= 90000 then
        CFG.enableKick = false
        CFG.kickCooldownMs = 2800
      end
      if saved.enableFeint == nil and saved.feintCooldownMs and saved.feintCooldownMs >= 90000 then
        CFG.enableFeint = false
        CFG.feintCooldownMs = 2200
      end
      if saved.enableSideDodge == nil and saved.sideDodgeCdMs and saved.sideDodgeCdMs >= 90000 then
        CFG.enableSideDodge = false
        CFG.sideDodgeCdMs = 2600
      end
      log_rgl("[AI-ENH] Loaded saved player config from " .. USER_CFG_PATH)
    end
  end
end

local function saveUserConfig()
  local f, err = io.open("ai_user_cfg.lua", "w")
  local usedPath = "ai_user_cfg.lua"
  if not f then
    f, usedPath = openModFile("lua/ai_user_cfg.lua", "w")
  end
  if not f then
    log_rgl("[AI-ENH] Failed to save ai_user_cfg.lua: " .. tostring(err))
    return
  end
  USER_CFG_PATH = usedPath
  f:write("return {\n")
  f:write(string.format("  reactChance = { %.2f, %.2f },\n", CFG.reactChance[1], CFG.reactChance[2]))
  f:write(string.format("  cap = %d,\n", CFG.cap))
  f:write(string.format("  eliteMinSkill = %.2f,\n", CFG.eliteMinSkill))
  f:write(string.format("  enableKick = %s,\n", tostring(CFG.enableKick)))
  f:write(string.format("  enableFeint = %s,\n", tostring(CFG.enableFeint)))
  f:write(string.format("  enableSideDodge = %s,\n", tostring(CFG.enableSideDodge)))
  f:write(string.format("  kickCooldownMs = %d,\n", CFG.kickCooldownMs))
  f:write(string.format("  feintCooldownMs = %d,\n", CFG.feintCooldownMs))
  f:write(string.format("  sideDodgeCdMs = %d,\n", CFG.sideDodgeCdMs))
  f:write(string.format("  steerEnabled = %s,\n", tostring(CFG.steerEnabled)))
  f:write(string.format("  antiStandoff = %s,\n", tostring(CFG.antiStandoff)))
  f:write("}\n")
  f:close()
end

-- 3. Auto-detect kick animation IDs from actions.txt
local KICK_ANIMS = {}
do
  local f = openModFile("actions.txt", "r")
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
    log_rgl("[AI-ENH] Auto-loaded kick anims from actions.txt")
  end
end

-- 4. Universal scored PBOD / FormAI global variable detector
local EXCLUDE_WORDS = {
  "count", "num", "size", "width", "depth", "spacing", "dist",
  "timer", "time", "index", "idx", "pos", "slot", "limit", "max",
  "min", "rate", "speed", "shield", "bash", "volley", "skirmish",
}
local function scoreFormVar(low)
  for _, w in ipairs(EXCLUDE_WORDS) do
    if low:find(w, 1, true) then return 0 end
  end
  if low == "g_formation_mode" or low == "formation_mode" or low == "formation_battle_mode" then
    return 100
  end
  if low:find("mode") or low:find("enable") or low:find("active") or low:find("toggle") or low:find("_on") then
    return 50
  end
  return 10
end

local hasFormAIMod  = false
local hasPBOD       = false
local hasFormations = false
local formVarIdx    = nil
local formVarName   = "none"
local bestFormScore = 0

do
  local f = openModFile("variables.txt", "r")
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
          local sc = scoreFormVar(low)
          if sc > bestFormScore then
            bestFormScore = sc
            formVarIdx    = idx
            formVarName   = varName
          end
          log_rgl(string.format("[AI-ENH] Detected variable: %s (idx=%d, score=%d)", varName, idx, sc))
        end
      end
    end
    f:close()
  end
end

if hasFormAIMod then
  local kind = (hasFormations and hasPBOD) and "FormAI + PBOD"
      or (hasPBOD and "PBOD only" or "FormAI only")
  log_rgl(string.format("[AI-ENH] Framework summary: %s | Toggle var: %s (idx=%s, score=%d)",
    kind, formVarName, tostring(formVarIdx), bestFormScore))
else
  log_rgl("[AI-ENH] Framework summary: Vanilla/Non-FormAI mod -> All AI features always enabled")
end

-- 5. Auto-detect safe native presentation & UI meshes
local HOST_PRSNT_ID = -1
local WHITE_MESH_ID = -1
local CHK_OFF_MESH  = -1
local CHK_ON_MESH   = -1

do
  local f = openModFile("presentations.txt", "r")
  if f then
    local idx = -1
    for line in f:lines() do
      local name = line:match("^prsnt_([%w_]+)")
      if name then
        idx = idx + 1
        if name == "name_kingdom" then
          HOST_PRSNT_ID = idx
          break
        elseif name == "multiplayer_duel_start_counter" and HOST_PRSNT_ID < 0 then
          HOST_PRSNT_ID = idx
        end
      end
    end
    f:close()
  end

  local fm = openModFile("meshes.txt", "r")
  if fm then
    local idx = -1
    for line in fm:lines() do
      local name = line:match("^mesh_([%w_]+)")
      if name then
        idx = idx + 1
        if name == "white_plane" then
          WHITE_MESH_ID = idx
        elseif name == "checkbox_off" then
          CHK_OFF_MESH = idx
        elseif name == "checkbox_on" then
          CHK_ON_MESH = idx
        end
      end
    end
    fm:close()
  end
end

local TI_PRSNT_LOAD  = (ti_on_presentation_load ~= nil) and ti_on_presentation_load or -60.0
local TI_PRSNT_EVENT = (ti_on_presentation_event_state_change ~= nil) and ti_on_presentation_event_state_change or -62.0

local HAS_POPUP_GUI = (HOST_PRSNT_ID >= 0 and WHITE_MESH_ID >= 0 and game.addPresentationTrigger ~= nil)
log_rgl(string.format(
  "[AI-ENH] GUI Popup Host -> prsnt=%d, white_plane=%d, chk_off=%d, chk_on=%d, addPrsnt=%s, tiLoad=%s, tiEvent=%s, enabled=%s",
  HOST_PRSNT_ID, WHITE_MESH_ID, CHK_OFF_MESH, CHK_ON_MESH,
  tostring(game.addPresentationTrigger ~= nil),
  tostring(ti_on_presentation_load),
  tostring(ti_on_presentation_event_state_change),
  tostring(HAS_POPUP_GUI)
))

---------------------------------------------------------------- MODERN NATIVE POPUP GUI (PAGE DOWN)
local KEY_PGDN     = 0xD1
local KEY_UP       = 0xC8
local KEY_DOWN     = 0xD0
local KEY_LEFT     = 0xCB
local KEY_RIGHT    = 0xCD
local KEY_BACK     = 0x0E
local KEY_ENTER    = 0x1C
local KEY_NUMENT   = 0x9C
local KEY_ESC      = 0x01

local aiMenuActive = false
local ui           = {} -- stores overlay IDs while popup is open

local function quickStr(text)
  return "@" .. tostring(text)
end

local function drawRect(x, y, w, h, color, alpha)
  if WHITE_MESH_ID < 0 then return -1 end
  game.create_mesh_overlay(0, WHITE_MESH_ID)
  local ov = game.reg[0]
  game.init_position(1)
  game.preg[1].o.x = x
  game.preg[1].o.y = y
  game.overlay_set_position(ov, 1)
  game.init_position(2)
  game.preg[2].o.x = w
  game.preg[2].o.y = h
  game.overlay_set_size(ov, 2)
  game.overlay_set_color(ov, color)
  game.overlay_set_alpha(ov, alpha or 0xFF)
  return ov
end

local function drawLabel(text, x, y, scale, color)
  game.create_text_overlay(0, quickStr(text), 0)
  local ov = game.reg[0]
  game.init_position(1)
  game.preg[1].o.x = x
  game.preg[1].o.y = y
  game.overlay_set_position(ov, 1)
  game.init_position(2)
  game.preg[2].o.x = scale or 850
  game.preg[2].o.y = scale or 850
  game.overlay_set_size(ov, 2)
  game.overlay_set_color(ov, color or 0xF0F4F8)
  return ov
end

local function drawNumBox(x, y, minVal, maxVal, curVal)
  game.create_number_box_overlay(0, minVal, maxVal)
  local ov = game.reg[0]
  game.init_position(1)
  game.preg[1].o.x = x
  game.preg[1].o.y = y
  game.overlay_set_position(ov, 1)
  game.overlay_set_val(ov, math.floor(curVal + 0.5))
  return ov
end

local function drawCheckbox(x, y, checked)
  local offId = (CHK_OFF_MESH >= 0) and CHK_OFF_MESH or WHITE_MESH_ID
  local onId  = (CHK_ON_MESH >= 0) and CHK_ON_MESH or WHITE_MESH_ID
  game.create_check_box_overlay(0, offId, onId)
  local ov = game.reg[0]
  game.init_position(1)
  game.preg[1].o.x = x
  game.preg[1].o.y = y
  game.overlay_set_position(ov, 1)
  game.overlay_set_val(ov, checked and 1 or 0)
  return ov
end

local function drawButton(text, x, y)
  game.create_game_button_overlay(0, quickStr(text))
  local ov = game.reg[0]
  game.init_position(1)
  game.preg[1].o.x = x
  game.preg[1].o.y = y
  game.overlay_set_position(ov, 1)
  return ov
end

local function buildPopupUI()
  ui = {}
  drawRect(211, 81, 578, 588, 0x3B82F6, 0xCC)
  drawRect(215, 85, 570, 580, 0x0F172A, 0xF0)
  drawRect(215, 602, 570, 63, 0x1E293B, 0xFF)
  drawRect(240, 348, 520, 2, 0x334155, 0xDD)

  drawLabel("AI ENHANCEMENT CONFIG", 355, 620, 1080, 0xFFFFFF)
  drawLabel("COMBAT & SPACING PARAMETERS", 245, 566, 760, 0x60A5FA)

  drawLabel("Low-Tier Block Rate (%):", 245, 522, 820, 0xE2E8F0)
  ui.numLowBlk = drawNumBox(635, 517, 0, 100, CFG.reactChance[1] * 100)

  drawLabel("Elite & Lord Block Rate (%):", 245, 477, 820, 0xE2E8F0)
  ui.numHighBlk = drawNumBox(635, 472, 0, 100, CFG.reactChance[2] * 100)

  drawLabel("Max Attackers Per Target (1-10):", 245, 432, 820, 0xE2E8F0)
  ui.numCap = drawNumBox(635, 427, 1, 10, CFG.cap)

  drawLabel("Elite Feint & Dodge Cutoff (%):", 245, 387, 820, 0xE2E8F0)
  ui.numElite = drawNumBox(635, 382, 0, 100, CFG.eliteMinSkill * 100)

  drawLabel("ACTIVE AI BEHAVIORS", 245, 318, 760, 0x60A5FA)

  ui.chkKick = drawCheckbox(248, 275, CFG.enableKick)
  drawLabel("Bot Kicks (All Tiers)", 280, 273, 810, 0xE2E8F0)

  ui.chkFeint = drawCheckbox(515, 275, CFG.enableFeint)
  drawLabel("Bot Feints (Elites)", 547, 273, 810, 0xE2E8F0)

  ui.chkDodge = drawCheckbox(248, 232, CFG.enableSideDodge)
  drawLabel("Sidestep Dodges (Elites)", 280, 230, 810, 0xE2E8F0)

  ui.chkSteer = drawCheckbox(515, 232, CFG.steerEnabled)
  drawLabel("Open-Field Line Spread", 547, 230, 810, 0xE2E8F0)

  ui.chkStandoff = drawCheckbox(248, 189, CFG.antiStandoff)
  drawLabel("Anti-Standoff Watchdog (Formation Fix)", 280, 187, 810, 0xE2E8F0)

  ui.btnReset = drawButton("Reset Defaults", 345, 118)
  ui.btnSave  = drawButton("Save & Close", 575, 118)
  game.presentation_set_duration(999999)
end

local function onPresentationLoad()
  if not aiMenuActive then return false end
  buildPopupUI()
  return true
end

local function onPresentationEvent(overlayId, val)
  if not aiMenuActive then return false end
  if overlayId == ui.numLowBlk then
    CFG.reactChance[1] = clamp01(val / 100)
  elseif overlayId == ui.numHighBlk then
    CFG.reactChance[2] = clamp01(val / 100)
  elseif overlayId == ui.numCap then
    CFG.cap = math.max(1, math.min(10, math.floor(val)))
  elseif overlayId == ui.numElite then
    CFG.eliteMinSkill = clamp01(val / 100)
  elseif overlayId == ui.chkKick then
    CFG.enableKick = (val == 1)
  elseif overlayId == ui.chkFeint then
    CFG.enableFeint = (val == 1)
  elseif overlayId == ui.chkDodge then
    CFG.enableSideDodge = (val == 1)
  elseif overlayId == ui.chkSteer then
    CFG.steerEnabled = (val == 1)
  elseif overlayId == ui.chkStandoff then
    CFG.antiStandoff = (val == 1)
  elseif overlayId == ui.btnReset then
    CFG.reactChance     = { 0.80, 0.97 }
    CFG.cap             = 3
    CFG.eliteMinSkill   = 0.40
    CFG.enableKick      = true
    CFG.enableFeint     = true
    CFG.enableSideDodge = true
    CFG.steerEnabled    = true
    CFG.antiStandoff    = true
    game.overlay_set_val(ui.numLowBlk, 80)
    game.overlay_set_val(ui.numHighBlk, 97)
    game.overlay_set_val(ui.numCap, 3)
    game.overlay_set_val(ui.numElite, 40)
    game.overlay_set_val(ui.chkKick, 1)
    game.overlay_set_val(ui.chkFeint, 1)
    game.overlay_set_val(ui.chkDodge, 1)
    game.overlay_set_val(ui.chkSteer, 1)
    game.overlay_set_val(ui.chkStandoff, 1)
  elseif overlayId == ui.btnSave then
    saveUserConfig()
    aiMenuActive = false
    game.presentation_set_duration(0)
    game.display_message("[AI Enhancement] Settings saved!", 0x55FF55)
  end
  return true
end

if HAS_POPUP_GUI then
  local ok, err = pcall(function()
    game.addPresentationTrigger(HOST_PRSNT_ID, TI_PRSNT_LOAD, 0, 0, onPresentationLoad)
    game.addPresentationTrigger(HOST_PRSNT_ID, TI_PRSNT_EVENT, 0, 0, function()
      return onPresentationEvent(game.trigger_param[1], game.trigger_param[2])
    end)
  end)
  if not ok then
    HAS_POPUP_GUI = false
    log_rgl("[AI-ENH] Presentation triggers unsupported in this WSE2 build (" .. tostring(err) .. ") -> falling back to text menu")
  end
end

-- Fallback text menu
local fallbackOpen   = false
local fallbackIdx    = 1
local lastPgDnMs     = 0

local FALLBACK_ITEMS = {
  { name = "Low-Tier Block Rate",   get = function() return math.floor(CFG.reactChance[1] * 100 + 0.5) .. "%" end, step = function(d) CFG.reactChance[1] = clamp01(CFG.reactChance[1] + d * 0.05) end },
  { name = "Elite/Lord Block Rate", get = function() return math.floor(CFG.reactChance[2] * 100 + 0.5) .. "%" end, step = function(d) CFG.reactChance[2] = clamp01(CFG.reactChance[2] + d * 0.05) end },
  { name = "Gang-Up Cap",           get = function() return tostring(CFG.cap) end,                                 step = function(d) CFG.cap = math.max(1, math.min(10, CFG.cap + d)) end },
  { name = "Elite Skill Cutoff",    get = function() return math.floor(CFG.eliteMinSkill * 100 + 0.5) .. "%" end,  step = function(d) CFG.eliteMinSkill = clamp01(CFG.eliteMinSkill + d * 0.05) end },
  { name = "Bot Kicks",             get = function() return CFG.enableKick and "ON" or "OFF" end,                  step = function() CFG.enableKick = not CFG.enableKick end },
  { name = "Bot Feints",            get = function() return CFG.enableFeint and "ON" or "OFF" end,                 step = function() CFG.enableFeint = not CFG.enableFeint end },
  { name = "Sidestep Dodges",       get = function() return CFG.enableSideDodge and "ON" or "OFF" end,             step = function() CFG.enableSideDodge = not CFG.enableSideDodge end },
  { name = "Line Spread Steering",  get = function() return CFG.steerEnabled and "ON" or "OFF" end,                step = function() CFG.steerEnabled = not CFG.steerEnabled end },
  { name = "Anti-Standoff Fix",     get = function() return CFG.antiStandoff and "ON" or "OFF" end,                step = function() CFG.antiStandoff = not CFG.antiStandoff end },
}

local function renderFallbackMenu()
  game.display_message("=== AI ENHANCEMENT CONFIG (Up/Down: Select | Left/Right: Edit | PgDn: Save) ===", 0xFFDD55)
  for i, item in ipairs(FALLBACK_ITEMS) do
    local p = (i == fallbackIdx) and ">> " or "   "
    local c = (i == fallbackIdx) and 0x55FF55 or 0xCCCCCC
    game.display_message(string.format("%s%s: [%s]", p, item.name, item.get()), c)
  end
end

local function pollConfigHotkey()
  local now = getTime()

  if game.key_clicked(KEY_PGDN) and (now - lastPgDnMs) > 350 then
    lastPgDnMs = now
    if HAS_POPUP_GUI then
      if aiMenuActive then
        saveUserConfig()
        aiMenuActive = false
        game.presentation_set_duration(0)
        game.display_message("[AI Enhancement] Settings saved!", 0x55FF55)
      else
        aiMenuActive = true
        game.start_presentation(HOST_PRSNT_ID)
      end
    else
      fallbackOpen = not fallbackOpen
      if fallbackOpen then
        renderFallbackMenu()
      else
        saveUserConfig()
        game.display_message("[AI Enhancement] Settings saved!", 0x55FF55)
      end
    end
    return
  end

  if HAS_POPUP_GUI and aiMenuActive and game.key_clicked(KEY_ESC) then
    aiMenuActive = false
    game.presentation_set_duration(0)
    return
  end

  if not fallbackOpen then return end

  if game.key_clicked(KEY_UP) then
    fallbackIdx = (fallbackIdx <= 1) and #FALLBACK_ITEMS or (fallbackIdx - 1)
    renderFallbackMenu()
  elseif game.key_clicked(KEY_DOWN) then
    fallbackIdx = (fallbackIdx >= #FALLBACK_ITEMS) and 1 or (fallbackIdx + 1)
    renderFallbackMenu()
  elseif game.key_clicked(KEY_LEFT) then
    FALLBACK_ITEMS[fallbackIdx].step(-1)
    renderFallbackMenu()
  elseif game.key_clicked(KEY_RIGHT) then
    FALLBACK_ITEMS[fallbackIdx].step(1)
    renderFallbackMenu()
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
    if not row then row = {}; grid[cx] = row end
    local cell = row[cy]
    if not cell then cell = {}; row[cy] = cell end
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
  return game.agent_is_human(a) and game.agent_is_alive(a)
      and game.agent_is_non_player(a) and (game.agent_get_horse(0, a) or -1) < 0
end

---------------------------------------------------------------- STATE TABLES & MISSION RESET
local nudging        = {}
local dodges         = {}
local pendingBlk     = {}
local blockStart     = {}
local goapState      = {}
local steering       = {}
local stuckSide      = {}
local lastMovingMs   = {}
local lastTargetDist = {}
local lastAliveCnt   = 0
local lastKillMs     = 0
local lastWatchMs    = 0

local function resetBattleState()
  nudging        = {}
  dodges         = {}
  pendingBlk     = {}
  blockStart     = {}
  goapState      = {}
  steering       = {}
  stuckSide      = {}
  lastMovingMs   = {}
  lastTargetDist = {}
  lastAliveCnt   = 0
  lastKillMs     = getTime()
  lastWatchMs    = 0
  aiMenuActive   = false
  fallbackOpen   = false
end

local function getGoap(a)
  local st = goapState[a]
  if not st then
    st = { goal = "PressAttack", plan = {}, cdKick = 0, cdFeint = 0, cdDodge = 0 }
    goapState[a] = st
  end
  return st
end

---------------------------------------------------------------- MISSION TEMPLATE CHECK
local tmplNameCache = {}
local tmplNamesLoaded = false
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
        end
      end
      f:close()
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
    if p and p >= 0 and (not game.agent_is_active or game.agent_is_active(p)) and game.agent_is_alive(p) then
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
    local order = (gap <= CFG.standoffMinDist) and 3 or 7
    if game.set_show_messages then game.set_show_messages(0) end
    for _, t in ipairs(teams) do
      if t ~= playerTeam then
        game.team_give_order(t, 0, order)
        game.team_give_order(t, 2, order)
      end
    end
    if game.set_show_messages then game.set_show_messages(1) end
    lastWatchMs = now
    log_rgl(string.format("[AI-ENH] Standoff Watchdog triggered (gap=%.1fm, order=%d)", gap, order))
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
              local wx = ax + ux * 5.0 + sepX * 2.5 + rx * sidestep
              local wy = ay + uy * 5.0 + sepY * 2.5 + ry * sidestep
              game.init_position(2)
              game.preg[2].o.x = wx
              game.preg[2].o.y = wy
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
local function onFastTick(tmpl)
  if isPeacefulMission(tmpl) then return true end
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
                  if game.agent_kick then game.agent_kick(a) end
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

---------------------------------------------------------------- TACTICAL TICK (0.20s)
local function onTacticalTick(tmpl)
  if isPeacefulMission(tmpl) then return true end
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
for i = 0, game.getNumTemplates() - 1 do
  game.addTrigger(i, TI_BEFORE_MISSION_START, 0, 0, function()
    resetBattleState()
    return true
  end)
  game.addTrigger(i, 0, 0, 0, function()
    pollConfigHotkey()
    return true
  end)
  game.addTrigger(i, CFG.fastTick, 0, 0, function() return onFastTick(i) end)
  game.addTrigger(i, CFG.tacticalTick, 0, 0, function() return onTacticalTick(i) end)
end
game.display_message("AI Enhancement: Active (Press Page Down in battle for Config)")