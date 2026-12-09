-- Nightly summary: open it from the menu, and get one notification when the
-- nightly task writes tonight's file. Decision logic is pure (_shouldNotify).
local config = require("daylog.config")
local core = require("daylog.core")

local M = {}

local SETTINGS_KEY = "daylog.summaryNotified"

local watcher, note = nil, nil -- module-level so they aren't garbage-collected

function M._path(dir, day) return dir .. "/" .. day .. ".md" end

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

function M.openToday()
  local file = M.todayPath()
  if hs.fs.attributes(file) then hs.open(file) else M.openFolder() end
end

function M.openFolder()
  hs.fs.mkdir(config.summaryDir)
  hs.open(config.summaryDir)
end

local function onChange(paths)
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
    note = hs.notify.new(function() hs.open(file) end, {
      title = "今天的小结写好了 📖",
      informativeText = "点这里打开，接着写日记和复盘",
      withdrawAfter = 0,
    }):send()
  end)
  if not ok then print("[daylog] summary notify failed: " .. tostring(err)) end
end

function M.start()
  if watcher then watcher:stop() end
  hs.fs.mkdir(config.summaryDir)
  watcher = hs.pathwatcher.new(config.summaryDir, onChange):start()
end

return M
