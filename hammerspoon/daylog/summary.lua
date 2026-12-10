-- Nightly summary: open it from the menu (as the HTML day view), get one
-- notification when the nightly task writes tonight's file, and keep each
-- day's HTML in step with its .md / .view/<day>.json. Decision logic is pure
-- (_shouldNotify, _daysToRender).
local config = require("daylog.config")
local core = require("daylog.core")

local M = {}

local SETTINGS_KEY = "daylog.summaryNotified"

local watcher, note, refreshTimer = nil, nil, nil -- module-level so they aren't garbage-collected
local pending, renderTimer, tasks = {}, nil, {} -- tasks: keep running renders alive

local DAY_PAT = "^%d%d%d%d%-%d%d%-%d%d$"

function M._path(dir, day) return dir .. "/" .. day .. ".md" end
function M._htmlPath(dir, day) return dir .. "/" .. day .. ".html" end

-- days whose HTML is stale: <dir>/<day>.md or <dir>/.view/<day>.json changed.
-- Ignores the .html files themselves (we write those), notes in subfolders, etc.
function M._daysToRender(dir, paths)
  local seen, out = {}, {}
  for _, p in ipairs(paths or {}) do
    local day = p:match("^" .. dir:gsub("%p", "%%%0") .. "/(%d%d%d%d%-%d%d%-%d%d)%.md$")
      or p:match("^" .. dir:gsub("%p", "%%%0") .. "/%.view/(%d%d%d%d%-%d%d%-%d%d)%.json$")
    if day and not seen[day] then seen[day] = true; out[#out + 1] = day end
  end
  table.sort(out)
  return out
end

local function shq(s) return "'" .. s:gsub("'", "'\\''") .. "'" end

local function renderArgs(day)
  return { "-I", hs.configdir .. "/daylog/tools/dayview.py", "--root", config.root,
    "--summary-dir", config.summaryDir, "--day", day }
end

-- synchronous (used right before opening); returns the html path or nil
function M.render(day)
  local cmd = config.python
  for _, a in ipairs(renderArgs(day)) do cmd = cmd .. " " .. shq(a) end
  local out, ok = hs.execute(cmd .. " 2>&1")
  if not ok then
    print("[daylog] dayview failed for " .. day .. ": " .. tostring(out))
    return nil
  end
  return M._htmlPath(config.summaryDir, day)
end

local function renderLater(day)
  pending[day] = true
  if renderTimer then renderTimer:stop() end
  renderTimer = hs.timer.doAfter(2, function()
    local days = pending
    pending, renderTimer = {}, nil
    for d in pairs(days) do
      local task
      task = hs.task.new(config.python, function(code, _, err)
        tasks[task] = nil
        if code ~= 0 then print("[daylog] dayview failed for " .. d .. ": " .. tostring(err)) end
      end, renderArgs(d))
      tasks[task] = true
      if not task:start() then tasks[task] = nil end
    end
  end)
end

-- minutes since the log day started (dayStartHour), so 00:30 sorts after 22:30
local function dayMinutes(t, dayStartHour)
  local d = os.date("*t", t)
  return ((d.hour - dayStartHour) % 24) * 60 + d.min
end

local function hhmmToDayMinutes(hhmm, dayStartHour)
  local h, m = hhmm:match("^(%d+):(%d+)$")
  return ((tonumber(h) - dayStartHour) % 24) * 60 + tonumber(m)
end

-- o = {now, day, changed (paths), fileExists, lastNotified, notifyAfter, dayStartHour}
-- Notify once per log day, when today's file is written after notifyAfter.
function M._shouldNotify(o)
  if o.lastNotified == o.day or not o.fileExists then return false end
  if dayMinutes(o.now, o.dayStartHour) < hhmmToDayMinutes(o.notifyAfter, o.dayStartHour) then
    return false
  end
  local want = o.day .. ".md"
  for _, p in ipairs(o.changed or {}) do
    if p:match("([^/]+)$") == want then return true end
  end
  return false
end

local function today() return core.dayKey(os.time(), config.dayStartHour) end

function M.todayPath() return M._path(config.summaryDir, today()) end

-- the HTML day view, freshly rendered; falls back to the .md, then the folder
function M.openDay(day)
  local html = M.render(day)
  if html and hs.fs.attributes(html) then return hs.open(html) end
  local md = M._path(config.summaryDir, day)
  if hs.fs.attributes(md) then hs.open(md) else M.openFolder() end
end

function M.openToday() M.openDay(today()) end

-- the .md, where the diary and review are written
function M.editDay(day)
  if not (type(day) == "string" and day:match(DAY_PAT)) then return end
  local md = M._path(config.summaryDir, day)
  if hs.fs.attributes(md) then hs.open(md) else M.openFolder() end
end

function M.editToday() M.editDay(today()) end

function M.openFolder()
  hs.fs.mkdir(config.summaryDir)
  hs.open(config.summaryDir)
end

local function onChange(paths)
  for _, day in ipairs(M._daysToRender(config.summaryDir, paths)) do renderLater(day) end
  local ok, err = pcall(function()
    local day = today()
    local file = M._path(config.summaryDir, day)
    if not M._shouldNotify({
      now = os.time(), day = day, changed = paths,
      fileExists = hs.fs.attributes(file) ~= nil,
      lastNotified = hs.settings.get(SETTINGS_KEY),
      notifyAfter = config.summaryNotifyAfter, dayStartHour = config.dayStartHour,
    }) then return end
    hs.settings.set(SETTINGS_KEY, day)
    if note then note:withdraw() end
    note = hs.notify.new(function() M.openDay(day) end, {
      title = "今天的小结写好了 📖",
      informativeText = "点这里打开，接着写日记和复盘",
      withdrawAfter = 0,
    }):send()
  end)
  if not ok then print("[daylog] summary notify failed: " .. tostring(err)) end
end

-- keep today's page current: called after each tap and on a timer. Only
-- re-renders a page that already exists (i.e. one you've opened or the
-- nightly task produced); the open browser tab reloads itself every minute.
function M.refreshToday()
  local day = today()
  if hs.fs.attributes(M._htmlPath(config.summaryDir, day)) then renderLater(day) end
end

function M.start()
  if watcher then watcher:stop() end
  if refreshTimer then refreshTimer:stop() end
  refreshTimer = hs.timer.doEvery(config.viewRefreshMin * 60, function()
    local ok, err = pcall(M.refreshToday)
    if not ok then print("[daylog] refresh failed: " .. tostring(err)) end
  end)
  hs.fs.mkdir(config.summaryDir)
  watcher = hs.pathwatcher.new(config.summaryDir, onChange):start()
  -- the "接着写" link in the HTML page: hammerspoon://daylog-edit?day=YYYY-MM-DD
  hs.urlevent.bind("daylog-edit", function(_, params) M.editDay(params and params.day) end)
end

return M
