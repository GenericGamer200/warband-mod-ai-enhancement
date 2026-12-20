-- AI Enhancement: step 4 - bot blocking skill driven by the troop's own stats.
--
-- skill (0..1) = weighted blend of the troop's best melee weapon proficiency and its level.
-- skill then sets three things:
--   * does the bot react to the swing at all        (reactChance)
--   * how long it takes to react                    (reactMs, with jitter)
--   * whether it picks the correct block direction  (dirAccuracy)
-- Reported per mode and skill band: hit% = share of swings that landed (late reactions count as failures).
-- A share of engagements stays "native" (no commands) as a control group, so the log can show
-- whether higher-skill bots really get hit less than the baseline.
-- Groups: S = defender has a shield, N = no shield, M = a rider is involved (reported separately).
-- Stay out of the fight while testing so you don't add noise.

game.display_message("AI Enhancement: Lua loaded (step 4)")
log_rgl("AI Enhancement: main.lua executed (step 4)")

---------------------------------------------------------------- config (all tunable)
local CFG = {
  tick          = 0.05,
  reach         = 4.0,    -- only swings aimed at someone this close count
  blockMs       = 450,    -- how long a commanded block is held
  readBackAfterCommand = false, -- step 3b read the defend action right after commanding; tests whether that matters
  controlShare  = 0.5,   -- half the swings are left native
  calibrate     = false,   -- skill comes from real troop stats
                          -- skill band gets data even if the armies are all one tier. Set false for real play.

  -- stats -> skill
  profRef       = 200,    -- proficiency counted as "master" in this module (adjust per mod)
  levelRef      = 40,     -- level counted as "veteran"
  profWeight    = 0.75,   -- skill = profWeight*prof + (1-profWeight)*level
  skillExponent = 1.0,    -- 1.0 = linear; >1 makes low skill worse, <1 more forgiving

  -- skill -> behaviour (value at skill 0, value at skill 1)
  reactChance   = { 0.55, 1.00 },
  reactMs       = { 600,  150  },
  dirAccuracy   = { 0.45, 0.97 },
  jitter        = 0.20,   -- +/- fraction applied to reactMs
}
local ENG_TIMEOUT, REPORT_TICKS, MAX_TROOP_LOG = 3000, 300, 12

math.randomseed(math.floor(getTime()))

---------------------------------------------------------------- helpers
local DIRN = { [0] = "down", "right", "left", "up" }
local function lerp(pair, s) return pair[1] + (pair[2] - pair[1]) * s end
local function clamp01(x) if x < 0 then return 0 elseif x > 1 then return 1 end return x end
local function otherDir(d)                      -- a random direction that is not d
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

-- troop stats are cached per troop id (they don't change during a battle)
local troopCache, troopLogged = {}, 0
local function troopSkill(troop)
  local c = troopCache[troop]
  if c then return c end
  local p1 = game.store_proficiency_level(0, troop, 0)   -- one handed
  local p2 = game.store_proficiency_level(0, troop, 1)   -- two handed
  local p3 = game.store_proficiency_level(0, troop, 2)   -- polearm
  local lvl = game.store_character_level(0, troop)
  local prof = math.max(p1 or 0, p2 or 0, p3 or 0)
  local raw = CFG.profWeight * clamp01(prof / CFG.profRef) + (1 - CFG.profWeight) * clamp01(lvl / CFG.levelRef)
  c = { skill = clamp01(raw) ^ CFG.skillExponent, prof = prof, level = lvl }
  troopCache[troop] = c
  if troopLogged < MAX_TROOP_LOG then
    troopLogged = troopLogged + 1
    log_rgl(string.format("[AI-ENH] troop id=%d level=%d prof(1h/2h/pole)=%d/%d/%d -> skill=%.2f",
      troop, lvl or -1, p1 or -1, p2 or -1, p3 or -1, c.skill))
  end
  return c
end

local function band(s) return s < 0.34 and "low" or (s < 0.67 and "mid" or "high") end

local eng, rows = {}, {}
local lastT = nil
local function newTs() return { ticks = 0, msTotal = 0, msMax = 0, dtSum = 0, dtN = 0, dtMin = 1e9, dtMax = 0 } end
local ts = newTs()
local cum = { cmds = 0, busy = 0, late = 0 }

local function getRow(key)
  local r = rows[key]
  if not r then r = { n = 0, blocked = 0, hit = 0, whiff = 0, timeout = 0, sk = 0, late = 0, hurt = 0, dmg = 0 }; rows[key] = r end
  return r
end

---------------------------------------------------------------- engagement logic
local function tryStart(agent, now)
  local look = game.agent_ai_get_look_target(0, agent)
  if not look or look < 0 then return end
  if not (game.agent_is_human(look) and game.agent_is_alive(look)) then return end
  if not game.agent_is_non_player(look) then return end
  if game.agent_get_team(0, agent) == game.agent_get_team(0, look) then return end
  local dir = game.agent_get_action_dir(0, agent)
  if dir < 0 or dir > 3 then return end

  game.agent_get_position(1, agent)
  game.agent_get_position(2, look)
  local a, b = game.preg[1], game.preg[2]
  local dist = a:dist(b)
  if dist > CFG.reach then return end

  -- group: M = a rider is involved, S = defender holds a shield, N = defender has no shield
  local dh = game.agent_get_horse(0, look)
  local ah = game.agent_get_horse(0, agent)
  local sh = game.agent_get_wielded_item(0, look, 1)
  local grp = (((dh or -1) >= 0) or ((ah or -1) >= 0)) and "M" or (((sh or -1) >= 0) and "S" or "N")

  local troop = game.agent_get_troop_id(0, look)
  local st = troopSkill(troop)
  local sk = CFG.calibrate and math.random() or st.skill
  -- extra diagnostics: defender's hit points now, and whether the defender is focused on THIS attacker
  local hp0 = game.store_agent_hit_points(0, look, 1)
  local lt  = game.agent_ai_get_look_target(0, look)
  local e = { def = look, dir = dir, dist = dist, t0 = now, skill = sk, grp = grp, hp0 = hp0 or 0, focus = (lt == agent) }

  if math.random() < CFG.controlShare then
    e.mode = "native"                         -- control group: no commands
    e.due = now + 200                         -- same eligibility timing as the others
  elseif math.random() < lerp(CFG.reactChance, sk) then
    e.mode = "skill"
    local ms = lerp(CFG.reactMs, sk) * (1 + (math.random() * 2 - 1) * CFG.jitter)
    e.due = now + ms
    e.cmd = (math.random() < lerp(CFG.dirAccuracy, sk)) and dir or otherDir(dir)
    e.dirOk = (e.cmd == dir)
  else
    e.mode = "noreact"                        -- skill roll said: not this time (native handles it)
    e.due = now + 200
  end
  eng[agent] = e
end

local function decide(e, now)
  if e.handled or now < e.due then return end
  e.handled = true
  local d = e.def
  if not game.agent_is_alive(d) then e.busy = true; return end
  if game.agent_get_attack_action(0, d) ~= 0 then   -- defender is mid-swing: cannot block
    e.busy = true
    cum.busy = cum.busy + 1
    return
  end
  if e.mode == "skill" then
    game.agent_set_defend_action(d, e.cmd, CFG.blockMs)
    if CFG.readBackAfterCommand then e.after = game.agent_get_defend_action(0, d) end
    e.sent = true
    cum.cmds = cum.cmds + 1
  end
end

local function finish(attacker, e, atk)
  local outcome
  if atk == 4 then outcome = "blocked"
  elseif atk == 3 then outcome = "hit"
  elseif atk == 0 then outcome = "whiff"
  else outcome = "timeout" end

  -- "busy" = defender was mid-swing (cannot block, same for every mode) -> reported separately.
  -- Everything else counts as "play", INCLUDING swings that ended before a slow bot reacted:
  -- reacting too late is a real failure of a low-skill bot and must not be filtered out.
  local late = not e.handled
  local status = e.busy and "busy" or "play"
  if late then cum.late = cum.late + 1 end

  -- damage the defender took during the swing window (independent of how the attacker's state is classified)
  local dmg
  if game.agent_is_alive(e.def) then
    local hp1 = game.store_agent_hit_points(0, e.def, 1) or e.hp0
    dmg = math.max(0, e.hp0 - hp1)
  else
    dmg = e.hp0
  end

  local keys = { status .. "/" .. e.mode .. "/" .. band(e.skill) .. "/" .. e.grp,
                 status .. "/" .. e.mode .. "/ALL/" .. e.grp,
                 status .. "/" .. e.mode .. (e.focus and "/FOCUS/" or "/OTHER/") .. e.grp }
  for _, key in ipairs(keys) do
    local r = getRow(key)
    r.n = r.n + 1; r[outcome] = r[outcome] + 1; r.sk = r.sk + e.skill
    if late then r.late = r.late + 1 end
    if dmg > 0 then r.hurt = r.hurt + 1 end
    r.dmg = r.dmg + dmg
  end

  log_rgl(string.format("[AI-ENH] eng %s %s skill=%.2f swing=%s cmd=%s dirOk=%s dist=%.1f grp=%s after=%s focus=%s dmg=%d outcome=%s",
    late and "late" or status, e.mode, e.skill, DIRN[e.dir] or e.dir, e.cmd and DIRN[e.cmd] or "-",
    tostring(e.dirOk), e.dist, e.grp, tostring(e.after), tostring(e.focus), dmg, outcome))
  eng[attacker] = nil
end

---------------------------------------------------------------- report
local function report()
  local keys = {}
  for k in pairs(rows) do keys[#keys + 1] = k end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local r = rows[k]
    if k:sub(1, 4) == "play" and r.n >= 8 then
      log_rgl(string.format("[AI-ENH] sum %-24s n=%3d meanSkill=%.2f hit%%=%4.1f hurt%%=%4.1f avgDmg=%4.1f blocked=%d hit=%d whiff=%d late=%d",
        k, r.n, r.sk / r.n, 100 * r.hit / r.n, 100 * r.hurt / r.n, r.dmg / r.n, r.blocked, r.hit, r.whiff, r.late))
    end
  end
  log_rgl(string.format("[AI-ENH] sum cmds=%d late=%d defenderBusy=%d", cum.cmds, cum.late, cum.busy))
  log_rgl(string.format("[AI-ENH] sum tick: realDt avg=%.0f min=%d max=%d ms | cost avg=%.2f max=%d ms (%d ticks)",
    ts.dtN > 0 and ts.dtSum / ts.dtN or 0, ts.dtMin == 1e9 and 0 or ts.dtMin, ts.dtMax,
    ts.msTotal / math.max(ts.ticks, 1), ts.msMax, ts.ticks))
  ts = newTs()
end

---------------------------------------------------------------- main tick
local function onTick()
  local now = getTime()
  if lastT then
    local dt = now - lastT
    ts.dtSum = ts.dtSum + dt; ts.dtN = ts.dtN + 1
    if dt < ts.dtMin then ts.dtMin = dt end
    if dt > ts.dtMax then ts.dtMax = dt end
  end
  lastT = now

  for agent in game.agentsIt() do
    if game.agent_is_human(agent) and game.agent_is_alive(agent) then
      local atk = game.agent_get_attack_action(0, agent)
      local e = eng[agent]
      if not e then
        if atk == 1 or atk == 2 then tryStart(agent, now) end
      elseif atk == 0 or atk == 3 or atk == 4 then
        finish(agent, e, atk)
      else
        decide(e, now)
      end
    end
  end

  for id, e in pairs(eng) do
    if now - e.t0 > ENG_TIMEOUT then finish(id, e, -1) end
  end

  local cost = getTime() - now
  ts.ticks = ts.ticks + 1
  ts.msTotal = ts.msTotal + cost
  if cost > ts.msMax then ts.msMax = cost end
  if ts.ticks >= REPORT_TICKS then report() end
  return true
end

for i = 0, game.getNumTemplates() - 1 do
  game.addTrigger(i, CFG.tick, 0, 0, onTick)
end
log_rgl(string.format("[AI-ENH] step 4 ready: calibrate=%s control=%.0f%% profRef=%d levelRef=%d reactMs=%d..%d dirAcc=%.2f..%.2f",
  tostring(CFG.calibrate), CFG.controlShare * 100, CFG.profRef, CFG.levelRef, CFG.reactMs[1], CFG.reactMs[2],
  CFG.dirAccuracy[1], CFG.dirAccuracy[2]))
