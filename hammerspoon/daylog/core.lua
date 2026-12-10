-- Pure logic: no hs.* calls. Times are epoch seconds in the local timezone.
local config = require("daylog.config")

local M = {}

function M.dayKey(t, dayStartHour)
  return os.date("%Y-%m-%d", t - dayStartHour * 3600)
end

function M.isoTs(t)
  local z = os.date("%z", t) -- e.g. +0800
  return os.date("%Y-%m-%dT%H:%M:%S", t) .. z:sub(1, 3) .. ":" .. z:sub(4, 5)
end

function M.makeRecord(t, fields)
  fields.ts = M.isoTs(t)
  fields.t = t
  return fields
end

function M.effectiveTaps(events)
  local undone = {}
  for _, e in ipairs(events) do
    if e.type == "undo" and e.target_ts then undone[e.target_ts] = true end
  end
  local out = {}
  for _, e in ipairs(events) do
    if e.type == "tap" and not undone[e.ts] then out[#out + 1] = e end
  end
  return out
end

local function countsAsWater(kind)
  for _, k in ipairs(config.countsAsWater) do
    if k == kind then return true end
  end
  return false
end

-- effective taps that count as a drink (water, and refill: see config.countsAsWater)
function M.waterTaps(events)
  local out = {}
  for _, e in ipairs(M.effectiveTaps(events)) do
    if countsAsWater(e.kind) then out[#out + 1] = e end
  end
  return out
end

-- kinds counted by their "start" taps only (nap, and every config toggle kind)
local function countsOnlyStart(kind)
  if kind == "nap" then return true end
  local k = config.kinds[kind]
  return k ~= nil and k.toggle == true
end

-- per-kind counts; `water` also includes refills (config.countsAsWater), `refill` stays its own count
function M.counts(events)
  local c = {}
  for _, k in ipairs(config.kindOrder) do c[k] = 0 end
  for _, e in ipairs(M.effectiveTaps(events)) do
    if c[e.kind] and (not countsOnlyStart(e.kind) or e.phase == "start") then c[e.kind] = c[e.kind] + 1 end
  end
  c.water = #M.waterTaps(events)
  return c
end

function M.lastWaterTap(events)
  local last
  for _, e in ipairs(M.waterTaps(events)) do
    if not last or e.t > last then last = e.t end
  end
  return last
end

function M.lastTap(events, kind)
  local last
  for _, e in ipairs(M.effectiveTaps(events)) do
    if e.kind == kind and (not last or e.t > last) then last = e.t end
  end
  return last
end

function M.lastUndoTarget(events)
  local taps = M.effectiveTaps(events)
  local last = taps[#taps]
  return last and last.ts or nil
end

-- time of the first effective tap of `kind` today, or nil
function M.onceDone(events, kind)
  for _, e in ipairs(M.effectiveTaps(events)) do
    if e.kind == kind then return e.t end
  end
  return nil
end

-- "none" | "sleeping" | "done", startT, endT
function M.napState(events)
  local startT, endT
  for _, e in ipairs(M.effectiveTaps(events)) do
    if e.kind == "nap" then
      if e.phase == "start" and not startT then startT = e.t
      elseif e.phase == "end" and startT and not endT then endT = e.t end
    end
  end
  if not startT then return "none" end
  if not endT then return "sleeping", startT end
  return "done", startT, endT
end

-- "idle" | "running", startT: running when the last effective tap of `kind` is a start
function M.toggleState(events, kind)
  local last
  for _, e in ipairs(M.effectiveTaps(events)) do
    if e.kind == kind and (not last or e.t >= last.t) then last = e end
  end
  if last and last.phase == "start" then return "running", last.t end
  return "idle"
end

function M.toggleActive(events, kind, now, maxSeconds)
  local state, startT = M.toggleState(events, kind)
  return state == "running" and now - startT < maxSeconds
end

-- latest reset tap (a tap of any kind in resetKinds), or nil if none.
-- See lastAwayBreak for the other way a sitting stretch ends.
function M.lastBreak(events, resetKinds)
  local reset = {}
  for _, k in ipairs(resetKinds or {}) do reset[k] = true end
  local best
  for _, e in ipairs(M.effectiveTaps(events)) do
    if reset[e.kind] and (not best or e.t > best) then best = e.t end
  end
  return best
end

local AWAY_PAIRS = { { "idle_start", "idle_end" }, { "lock", "unlock" }, { "sleep", "wake" } }

-- {start, end} of each start/end session of `kind` (effective taps only). An
-- unfinished one ends at the next start, now, or start + maxSeconds, whichever
-- comes first.
function M.sessionIntervals(events, kind, now, maxSeconds)
  local out, open = {}, nil
  local function close(t)
    local e = math.min(t, open + maxSeconds)
    if e > open then out[#out + 1] = { open, e } end
    open = nil
  end
  for _, e in ipairs(M.effectiveTaps(events)) do
    if e.kind == kind and e.t then
      if e.phase == "start" then
        if open then close(e.t) end
        open = e.t
      elseif e.phase == "end" and open then
        out[#out + 1] = { open, e.t }
        open = nil
      end
    end
  end
  if open then close(now) end
  return out
end

-- pieces of [s, e) not covered by any interval in cover (sorted or not)
local function subtract(s, e, cover)
  local pieces = { { s, e } }
  for _, c in ipairs(cover or {}) do
    local next_ = {}
    for _, p in ipairs(pieces) do
      if c[2] <= p[1] or c[1] >= p[2] then
        next_[#next_ + 1] = p
      else
        if c[1] > p[1] then next_[#next_ + 1] = { p[1], c[1] } end
        if c[2] < p[2] then next_[#next_ + 1] = { c[2], p[2] } end
      end
    end
    pieces = next_
  end
  return pieces
end

-- End time of the latest closed away period (idle / lock / sleep, overlapping
-- ones merged, time inside `present` intervals such as reading taken out)
-- lasting at least minSeconds, or nil. idle_start is written once input has
-- been idle a while, so it is dated back by its `idle` field (idleSeconds for
-- records without one). Same rule as daystats.py.
function M.lastAwayBreak(activity, minSeconds, idleSeconds, present)
  local periods = {}
  for _, pair in ipairs(AWAY_PAIRS) do
    local start
    for _, r in ipairs(activity or {}) do
      if r.t and r.type == pair[1] and not start then
        start = r.t
        if r.type == "idle_start" then
          local idle = r.idle
          if type(idle) ~= "number" or idle < 0 then idle = idleSeconds end
          start = r.t - math.floor(idle)
        end
      elseif r.t and r.type == pair[2] and start then
        periods[#periods + 1] = { start, r.t }
        start = nil
      end
    end
  end
  table.sort(periods, function(a, b) return a[1] < b[1] end)
  local best, cur
  local function close()
    if not cur then return end
    for _, p in ipairs(subtract(cur[1], cur[2], present)) do
      if p[2] - p[1] >= minSeconds and (not best or p[2] > best) then best = p[2] end
    end
  end
  for _, p in ipairs(periods) do
    if cur and p[1] <= cur[2] then
      if p[2] > cur[2] then cur[2] = p[2] end
    else
      close(); cur = { p[1], p[2] }
    end
  end
  close()
  return best
end

-- an activity-type record means the user is back at the computer
function M.isActivityRecord(r, ignoredBundles)
  local t = r.type
  if t == "focus" then return not M.isExcluded(r.bundle, ignoredBundles or {}) end
  return t == "idle_end" or t == "unlock" or t == "wake"
end

-- true only while a nap is open, no activity record followed its start, and
-- it began less than maxSeconds (default 3 h) ago
function M.napActive(events, activityRecords, now, ignoredBundles, maxSeconds)
  local state, startT = M.napState(events)
  if state ~= "sleeping" then return false end
  if now - startT >= (maxSeconds or 3 * 3600) then return false end
  for _, r in ipairs(activityRecords or {}) do
    if r.t and r.t > startT and M.isActivityRecord(r, ignoredBundles) then return false end
  end
  return true
end

function M.intervalDue(o)
  local base = o.lastTap or o.firstActive
  if not base then return false end
  if o.now - base < o.interval * 60 then return false end
  if o.lastReminder and o.now - o.lastReminder < o.repeat_ * 60 then return false end
  return true
end

-- "HH:MM" on the same calendar day as `now`, as epoch seconds
local function todayAt(now, hhmm)
  local h, m = hhmm:match("^(%d+):(%d+)$")
  local d = os.date("*t", now)
  d.hour, d.min, d.sec = tonumber(h), tonumber(m), 0
  return os.time(d)
end

function M.mealDue(o)
  if o.lastMeal and o.lastMeal >= todayAt(o.now, o.since) then return false end
  local sent = #(o.sentTimes or {})
  local at = todayAt(o.now, o.at)
  if sent == 0 then return o.now >= at end
  if sent == 1 then
    -- 30 min after the first reminder actually went out (not after `at`)
    local first = math.min(table.unpack(o.sentTimes))
    return o.now >= math.max(at, first) + 30 * 60
  end
  return false
end

function M.inRemindHours(now, startHour, endHour)
  local h = tonumber(os.date("%H", now))
  return h >= startHour and h < endHour
end

function M.isExcluded(bundleID, list)
  if not bundleID then return false end
  for _, b in ipairs(list) do
    if b == bundleID then return true end
  end
  return false
end

return M
