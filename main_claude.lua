-- AI Enhancement: gang-up limiter experiment.
--
-- The census showed ~54% of engaged bots are in groups of 3+ on one target while ~half of the
-- fighters are not in contact. This script tests a first behaviour lever for that:
--   * Only team CFG.limTeam is controlled. The other team is the untouched control group.
--   * When a target has more than CFG.cap attackers (all within reach), the surplus attackers that
--     are farthest away and not mid-swing are sent with agent_set_scripted_destination toward the
--     nearest enemy that has fewer than CFG.cap attackers.
--   * A redirect ends when the bot is engaged with a different, less crowded enemy ("engaged"),
--     or after CFG.redirectMs ("timeout"). Then scripted mode is cleared and the AI re-thinks.
-- Reports compare attackers-per-target and idle share for LIMITED attackers vs FREE attackers.
-- Use infantry-only armies. Save your previous main.lua first - this replaces it.

game.display_message("AI Enhancement: Lua loaded (gang-up limiter)")
log_rgl("AI Enhancement: main.lua executed (limiter)")

local CFG = {
  tick = 0.25, reach = 3.5,
  limTeam = 1,          -- team whose surplus attackers get redirected (the other team is the control)
  cap = 3,              -- attackers allowed on one target before surplus is redirected
  altRange = 15,        -- how far a redirected bot may look for a less crowded enemy (m)
  redirectMs = 3000,    -- give up on a redirect after this long
  maxPerTick = 3,       -- redirects issued per tick
  maxActive = 24,       -- redirects active at once
  report = 40,          -- ticks per report line
  logEvents = 25,       -- detailed redirect event lines (then counts only)
}

local function newClass() return { engaged = 0, targets = 0, crowded = 0, free = 0, idle = 0, g1 = 0, g2 = 0, g3 = 0, g4 = 0 } end
local function newWin() return { ticks = 0, lim = newClass(), ctl = newClass(), issued = 0, engaged = 0, timeout = 0, lost = 0, alive0 = 0, alive1 = 0, costMs = 0 } end
local win, tot = newWin(), newWin()
local R = {}                 -- active redirects [agentId] = { t0, from, alt }
local nActive, eventsLogged = 0, 0

local function isFree(agent)
  return game.agent_is_human(agent) and game.agent_is_alive(agent)
     and (game.agent_get_horse(0, agent) or -1) < 0
end

local function classAdd(a, b) for k, v in pairs(b) do a[k] = a[k] + v end end
local function winAdd(a, b)
  classAdd(a.lim, b.lim); classAdd(a.ctl, b.ctl)
  for _, k in ipairs({ "ticks", "issued", "engaged", "timeout", "lost", "costMs" }) do a[k] = a[k] + b[k] end
  a.alive0, a.alive1 = b.alive0, b.alive1
end

local function classLine(name, c)
  local t = math.max(c.targets, 1)
  return string.format("%s: attackers/target=%.2f crowded(3+)=%.0f%% idle=%.0f%% groups 1:%.0f%% 2:%.0f%% 3:%.0f%% 4+:%.0f%%",
    name, c.engaged / t, 100 * c.crowded / math.max(c.engaged, 1), 100 * c.idle / math.max(c.free, 1),
    100 * c.g1 / t, 100 * c.g2 / t, 100 * c.g3 / t, 100 * c.g4 / t)
end

local function report(tag, w)
  log_rgl(string.format("[AI-ENH] limiter %s ticks=%d alive team0=%d team1=%d | redirects issued=%d engaged=%d timeout=%d lost=%d | cost avg=%.2fms",
    tag, w.ticks, w.alive0, w.alive1, w.issued, w.engaged, w.timeout, w.lost, w.costMs / math.max(w.ticks, 1)))
  log_rgl("[AI-ENH] limiter   LIMITED(team" .. CFG.limTeam .. ") " .. classLine("", w.lim))
  log_rgl("[AI-ENH] limiter   CONTROL(team" .. (1 - CFG.limTeam) .. ") " .. classLine("", w.ctl))
end

local function endRedirect(a, result)
  game.agent_clear_scripted_mode(a)
  game.agent_force_rethink(a)
  R[a] = nil
  nActive = nActive - 1
  win[result] = win[result] + 1
end

local function onTick()
  local t0 = getTime()
  local now = t0

  -- 1. snapshot of everyone on foot
  local P, team, free = {}, {}, {}
  local alive = { [0] = 0, [1] = 0 }
  for agent in game.agentsIt() do
    if isFree(agent) then
      game.agent_get_position(1, agent)
      local o = game.preg[1].o
      P[agent] = { o.x, o.y }
      local tm = game.agent_get_team(0, agent)
      team[agent] = tm
      free[#free + 1] = agent
      alive[tm] = (alive[tm] or 0) + 1
    end
  end
  local function dist(a, b) local dx, dy = P[a][1] - P[b][1], P[a][2] - P[b][2]; return math.sqrt(dx * dx + dy * dy) end

  -- 2. who is engaged with whom
  local counts, list, engagedWith = {}, {}, {}
  for _, a in ipairs(free) do
    local t = game.agent_ai_get_look_target(0, a)
    if t and t >= 0 and P[t] and team[t] ~= team[a] then
      local d = dist(a, t)
      if d <= CFG.reach then
        counts[t] = (counts[t] or 0) + 1
        list[t] = list[t] or {}
        list[t][#list[t] + 1] = { a, d }
        engagedWith[a] = t
      end
    end
  end

  -- 2b. statistics are taken BEFORE we command anything this tick (limited = attackers of limTeam, i.e. targets NOT on limTeam)
  for t, n in pairs(counts) do
    local c = (team[t] ~= CFG.limTeam) and win.lim or win.ctl
    if n > 0 then
      c.targets = c.targets + 1
      c.engaged = c.engaged + n
      if n >= 3 then c.crowded = c.crowded + n end
      if n == 1 then c.g1 = c.g1 + 1 elseif n == 2 then c.g2 = c.g2 + 1 elseif n == 3 then c.g3 = c.g3 + 1 else c.g4 = c.g4 + 1 end
    end
  end
  for _, a in ipairs(free) do
    local c = (team[a] == CFG.limTeam) and win.lim or win.ctl
    c.free = c.free + 1
    if not engagedWith[a] then c.idle = c.idle + 1 end
  end

  -- 3. resolve running redirects
  for a, r in pairs(R) do
    if not P[a] then
      endRedirect(a, "lost")
    else
      local t = engagedWith[a]
      if t and t ~= r.from and (counts[t] or 0) <= CFG.cap then
        endRedirect(a, "engaged")
      elseif now - r.t0 > CFG.redirectMs then
        endRedirect(a, "timeout")
      end
    end
  end

  -- 4. issue new redirects for surplus attackers of the limited team
  local issued = 0
  for t, n in pairs(counts) do
    if n > CFG.cap and team[t] ~= CFG.limTeam then      -- attackers on t belong to limTeam
      table.sort(list[t], function(x, y) return x[2] > y[2] end)   -- farthest first
      local surplus = n - CFG.cap
      for _, e in ipairs(list[t]) do
        if surplus <= 0 or issued >= CFG.maxPerTick or nActive >= CFG.maxActive then break end
        local a = e[1]
        if not R[a] and game.agent_is_non_player(a) and game.agent_get_attack_action(0, a) == 0 then
          local alt, altD = nil, CFG.altRange
          for _, c in ipairs(free) do
            if team[c] ~= CFG.limTeam and c ~= t and (counts[c] or 0) < CFG.cap then
              local d = dist(a, c)
              if d < altD then alt, altD = c, d end
            end
          end
          if alt then
            game.agent_get_position(3, alt)
            game.agent_set_scripted_destination(a, 3, 1, 0)
            R[a] = { t0 = now, from = t, alt = alt }
            nActive = nActive + 1
            counts[alt] = (counts[alt] or 0) + 1       -- avoid sending everyone to the same new target
            counts[t] = counts[t] - 1
            surplus = surplus - 1
            issued = issued + 1
            win.issued = win.issued + 1
            if eventsLogged < CFG.logEvents then
              eventsLogged = eventsLogged + 1
              log_rgl(string.format("[AI-ENH] limiter redirect agent=%d from=%d(n=%d) to=%d dist=%.1fm", a, t, n, alt, altD))
            end
          end
        end
      end
    end
  end

  win.ticks = win.ticks + 1
  win.alive0, win.alive1 = alive[0], alive[1]
  win.costMs = win.costMs + (getTime() - t0)
  if win.ticks >= CFG.report then
    report("window", win)
    winAdd(tot, win)
    report("total ", tot)
    win = newWin()
  end
  return true
end

for i = 0, game.getNumTemplates() - 1 do
  game.addTrigger(i, CFG.tick, 0, 0, onTick)
end
log_rgl(string.format("[AI-ENH] limiter ready: limTeam=%d cap=%d reach=%.1fm altRange=%dm redirect<=%dms",
  CFG.limTeam, CFG.cap, CFG.reach, CFG.altRange, CFG.redirectMs))
