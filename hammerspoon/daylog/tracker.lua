-- tracker.lua: focus/idle/lock/sleep activity records and periodic screenshots.
-- Every callback is pcall-wrapped: a tracker error must never break taps.
local config = require("daylog.config")
local core = require("daylog.core")
local store = require("daylog.store")
local ui = require("daylog.ui")

local M = {}

-- module-level so nothing is garbage collected
local wf, cafWatcher, idleTimer, shotTimer, cleanupTimer
local locked, asleep, idling = false, false, false
local lastFocus -- { app=, title= } of last written focus record
local warnedSnapshot = false
local firstToday -- cached { day=, t= }

local function safe(name, fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then print("[daylog] tracker " .. name .. " error: " .. tostring(err)) end
  end
end

local function today() return core.dayKey(os.time(), config.dayStartHour) end

local function write(fields)
  local now = os.time()
  local day = core.dayKey(now, config.dayStartHour)
  local rec = core.makeRecord(now, fields)
  local ok = store.append(day, "activity", rec)
  if ok and core.isActivityRecord(rec, config.ignoredFocusBundles)
    and (not firstToday or firstToday.day ~= day) then
    -- the cache is empty after a reload: look the day's first activity up in the
    -- records (this one is already there) instead of taking this record's time
    firstToday = nil
    M.firstActiveToday()
  end
  return ok
end

-- time of the first activity record in recs, or nil
function M._firstActivity(recs, ignored)
  for _, r in ipairs(recs) do
    if r.t and core.isActivityRecord(r, ignored) then return r.t end
  end
  return nil
end

function M.isActive()
  return not locked and not asleep and hs.host.idleTime() < config.idleSeconds
end

function M.firstActiveToday()
  local day = today()
  if firstToday and firstToday.day == day then return firstToday.t end
  local t = M._firstActivity(store.read(day, "activity"), config.ignoredFocusBundles)
  if t then firstToday = { day = day, t = t } end
  return t
end

-- Pure decision: state = {active, paused, napping, frontBundle}; -> ok, reason
function M._shouldShoot(state, excluded)
  if not state.active then return false, "inactive" end
  if state.paused then return false, "paused" end
  if state.napping then return false, "napping" end
  if core.isExcluded(state.frontBundle, excluded) then
    return false, "excluded app in front: " .. state.frontBundle
  end
  return true
end

local function recordFocus(win, retried)
  if not win then return end
  local app = win:application()
  if not app then return end
  local bundle = app:bundleID()
  if core.isExcluded(bundle, config.ignoredFocusBundles) then
    -- a banner/Spotlight stole focus: record what is really in front instead
    -- (recordFocus skips it when it equals the last written focus)
    if retried then return end
    local front = hs.application.frontmostApplication()
    local fw = hs.window.focusedWindow()
    local real = (fw and fw:application() and not core.isExcluded(fw:application():bundleID(), config.ignoredFocusBundles)) and fw
      or (front and not core.isExcluded(front:bundleID(), config.ignoredFocusBundles) and front:focusedWindow())
    if real then recordFocus(real, true) end
    return
  end
  local name = app:name() or ""
  local title = core.isExcluded(bundle, config.excludedBundles) and "" or (win:title() or "")
  if lastFocus and lastFocus.app == name and lastFocus.title == title then return end
  if write({ type = "focus", app = name, bundle = bundle, title = title }) then
    lastFocus = { app = name, title = title }
  end
end

local function targetScreen()
  local fw = hs.window.focusedWindow()
  return (fw and fw:screen()) or hs.screen.mainScreen()
end

-- Side-by-side layout for stitching several screens into one picture.
-- frames: list of {x, y, w, h} screen frames (points). Screens go left to
-- right by their position (then top to bottom), each scaled to width `w`.
-- Returns order (indexes into frames), per-screen rects, total width, height.
function M._stitchLayout(frames, w)
  local order = {}
  for i in ipairs(frames) do order[#order + 1] = i end
  table.sort(order, function(a, b)
    local fa, fb = frames[a], frames[b]
    if fa.x ~= fb.x then return fa.x < fb.x end
    return fa.y < fb.y
  end)
  local rects, height = {}, 0
  for n, i in ipairs(order) do
    local h = math.floor(w * frames[i].h / frames[i].w + 0.5)
    rects[n] = { x = (n - 1) * w, y = 0, w = w, h = h }
    if h > height then height = h end
  end
  return order, rects, #order * w, height
end

-- one image of every screen (or nil); a single screen is returned as-is
local function snapshotAll()
  local screens = hs.screen.allScreens()
  if #screens <= 1 then
    local s = screens[1] or targetScreen()
    return s and s:snapshot(), 1
  end
  local frames, imgs = {}, {}
  for i, s in ipairs(screens) do
    frames[i] = s:fullFrame()
    imgs[i] = s:snapshot()
    if not imgs[i] then return nil end
  end
  local order, rects, W, H = M._stitchLayout(frames, config.shotMaxWidth)
  local c = hs.canvas.new({ x = 0, y = 0, w = W, h = H })
  c[1] = { type = "rectangle", action = "fill", fillColor = { white = 0.1 } }
  for n, i in ipairs(order) do
    c[n + 1] = { type = "image", image = imgs[i], imageScaling = "scaleToFit", frame = rects[n] }
  end
  local img = c:imageFromCanvas()
  c:delete()
  return img, #screens
end
M._snapshotAll = snapshotAll -- for manual checks

function M._shootNow()
  local target = targetScreen()
  if not target then return end
  local ok = M._shouldShoot({
    active = M.isActive(),
    paused = ui.isShotPaused(),
    napping = ui.isNapping(),
    frontBundle = (function() local a = hs.application.frontmostApplication(); return a and a:bundleID() end)(),
  }, config.shotExcludedBundles)
  if not ok then return end
  local img, nScreens
  if config.shotAllScreens then img, nScreens = snapshotAll() else img, nScreens = target:snapshot(), 1 end
  if not img then
    if not warnedSnapshot then
      warnedSnapshot = true
      print("[daylog] snapshot failed: check Screen Recording permission")
    end
    return
  end
  local path = store.dayDir(today()) .. "/shots/" .. os.date("%H%M") .. ".jpg"
  if hs.fs.attributes(path) then return end
  if not img:saveToFile(path, "jpg") then
    print("[daylog] snapshot save failed: " .. path)
    return
  end
  -- NSImage:size() only changes point size; resample real pixels with sips
  local w = tonumber((hs.execute('/usr/bin/sips -g pixelWidth "' .. path .. '" 2>/dev/null | /usr/bin/awk \'/pixelWidth/{print $2}\'')))
  local maxW = config.shotMaxWidth * (nScreens or 1)
  if w and w > maxW then
    hs.execute('/usr/bin/sips --resampleWidth ' .. maxW .. ' "' .. path .. '" >/dev/null 2>&1')
  end
end

local function checkIdle()
  local idle = hs.host.idleTime()
  if not idling and idle >= config.idleSeconds then
    idling = true
    -- idle = seconds since the last input, so the stats can date the period from then
    write({ type = "idle_start", idle = math.floor(idle) })
  elseif idling and idle < config.idleSeconds then
    idling = false
    write({ type = "idle_end" })
  end
end

-- write a pending idle_end right away (wake/unlock) so it precedes later records
local function closeIdle()
  if idling then idling = false; write({ type = "idle_end" }) end
end

local function seedIdling()
  local recs = store.read(today(), "activity")
  for i = #recs, 1, -1 do
    local t = recs[i].type
    if t == "idle_start" then return true end
    if t == "idle_end" then return false end
  end
  return false
end

local function stopAll()
  if wf then wf:unsubscribeAll(); wf = nil end
  if cafWatcher then cafWatcher:stop(); cafWatcher = nil end
  for _, t in ipairs({ idleTimer or false, shotTimer or false, cleanupTimer or false }) do
    if t then t:stop() end
  end
  idleTimer, shotTimer, cleanupTimer = nil, nil, nil
end

local function cleanup() store.cleanupShots(os.time(), config.shotKeepDays) end

function M.start()
  stopAll()
  locked, asleep, lastFocus = false, false, nil
  idling = seedIdling()

  local ev = hs.caffeinate.watcher
  cafWatcher = hs.caffeinate.watcher.new(safe("caffeinate", function(e)
    if e == ev.screensDidLock or e == ev.screensaverDidStart then
      locked = true; write({ type = "lock" })
    elseif e == ev.screensDidUnlock or e == ev.screensaverDidStop then
      locked = false; write({ type = "unlock" }); closeIdle()
    elseif e == ev.systemWillSleep then
      asleep = true; write({ type = "sleep" })
    elseif e == ev.systemDidWake then
      asleep = false; write({ type = "wake" }); closeIdle()
    end
  end))
  cafWatcher:start()

  wf = hs.window.filter.new(true)
  wf:subscribe(hs.window.filter.windowFocused, safe("focus", function(win) recordFocus(win) end))
  wf:subscribe(hs.window.filter.windowTitleChanged, safe("title", function(win)
    local fw = hs.window.focusedWindow()
    if win and fw and win:id() == fw:id() then recordFocus(win) end
  end))

  idleTimer = hs.timer.doEvery(30, safe("idle", checkIdle))
  shotTimer = hs.timer.new(config.shotIntervalMin * 60, safe("shot", M._shootNow))
  shotTimer:setNextTrigger(60)
  shotTimer:start()
  cleanupTimer = hs.timer.doAt("04:05", "1d", safe("cleanup", cleanup))
  safe("cleanup", cleanup)()
end

return M
