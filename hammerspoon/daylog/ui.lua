-- Menu bar, hotkeys, alerts, undo, screenshot pause.
local config = require("daylog.config")
local core = require("daylog.core")
local store = require("daylog.store")

local M = {}

local PAUSE_SECONDS = 3600

-- module-level locals keep hs objects from being garbage-collected
local menubar, hotkeys, refreshTimer, pauseTimer, chooser = nil, {}, nil, nil, nil
local onTapCb = function() end
local shotPaused = false
local lastTap = nil -- { clock=, sec=, kind= } of the last accepted tap

local function today() return core.dayKey(os.time(), config.dayStartHour) end

local function readEvents() return store.read(today(), "events") end

-- pure helpers ---------------------------------------------------------

local MEAL_MARKS = { { "breakfast", "早" }, { "lunch", "午" }, { "dinner", "晚" }, { "tea", "茶" } }

function M._title(counts, napping)
  local meals = {}
  for _, m in ipairs(MEAL_MARKS) do
    meals[#meals + 1] = m[2] .. (counts[m[1]] > 0 and "✓" or "–")
  end
  return string.format("%s%d %s%d %s%d %s%s",
    config.kinds.water.emoji, counts.water,
    config.kinds.refill.emoji, counts.refill,
    config.kinds.toilet.emoji, counts.toilet,
    table.concat(meals), napping and (" " .. config.kinds.nap.emoji) or "")
end

local MOD_SYMBOLS = { alt = "⌥", ctrl = "⌃", shift = "⇧", cmd = "⌘" }

local function hotkeyHint(kind)
  local s = ""
  for _, m in ipairs(config.hotkeyMods) do s = s .. (MOD_SYMBOLS[m] or m) end
  return s .. config.kinds[kind].hotkey
end

local function hhmm(t) return os.date("%H:%M", t) end

-- menu item text for a kind; withHint=false drops the hotkey suffix
local function menuText(kind, events, withHint)
  local k = config.kinds[kind]
  local text
  if kind == "nap" then
    local state, s, e = core.napState(events)
    if state == "none" then text = k.emoji .. " 开始午睡"
    elseif state == "sleeping" then text = k.emoji .. " 结束午睡"
    else text = k.emoji .. " " .. k.label .. " ✓ " .. hhmm(s) .. "–" .. hhmm(e) end
  elseif k.toggle then
    local state, startT = core.toggleState(events, kind)
    if state == "running" then
      text = k.emoji .. " 结束" .. k.label .. "（" .. hhmm(startT) .. " 开始）"
    else
      text = k.emoji .. " 开始" .. k.label
    end
  elseif k.once and core.onceDone(events, kind) then
    text = k.emoji .. " " .. k.label .. " ✓ " .. hhmm(core.onceDone(events, kind))
  else
    text = k.emoji .. " " .. k.label
  end
  if withHint ~= false and k.hotkey then return text .. "    " .. hotkeyHint(kind) end
  return text
end

function M._menuTitle(kind, events) return menuText(kind, events, true) end

-- menu structure from config.menuLayout: { title, kind } | { title = "-" } | { title, menu = {...} }
function M._menuItems(events)
  local function item(kind) return { title = M._menuTitle(kind, events), kind = kind } end
  local out = {}
  for _, e in ipairs(config.menuLayout) do
    if e == "-" then out[#out + 1] = { title = "-" }
    elseif type(e) == "table" then
      local sub = {}
      for _, kind in ipairs(e.kinds) do sub[#sub + 1] = item(kind) end
      out[#out + 1] = { title = e.label, menu = sub }
    else out[#out + 1] = item(e) end
  end
  return out
end

-- quick picker rows for every kind, in kindOrder
function M._pickerChoices(events)
  local out = {}
  for _, kind in ipairs(config.kindOrder) do
    local k = config.kinds[kind]
    out[#out + 1] = {
      text = menuText(kind, events, false),
      subText = (k.pinyin or "") .. (k.hotkey and ("  " .. hotkeyHint(kind)) or ""),
      kind = kind,
    }
  end
  return out
end

-- label of a tap record; nap taps read as start/end
local function tapLabel(e)
  local ck = config.kinds[e.kind]
  if ck and ck.toggle then
    if e.phase == "start" then return "开始" .. ck.label elseif e.phase == "end" then return "结束" .. ck.label end
  end
  if e.kind == "nap" then
    if e.phase == "start" then return "开始午睡" elseif e.phase == "end" then return "结束午睡" end
  end
  local k = config.kinds[e.kind]
  return k and k.label or tostring(e.kind)
end

-- Debounce: only the SAME kind within 1 s is dropped. A different kind landing
-- in the same os.time() second as the previous accepted tap gets t = prevSec+1
-- so tap ts stays unique (undo matches by ts). -> accept, tToUse
function M._debounce(prev, kind, clockNow, secNow)
  if not prev then return true, secNow end
  if prev.kind == kind and clockNow - prev.clock < 1 then return false end
  if secNow <= prev.sec then return true, prev.sec + 1 end
  return true, secNow
end

-- effective taps, newest first, as { text = "HH:MM 喝水" }
function M._recordList(events)
  local taps = core.effectiveTaps(events)
  local out = {}
  for i = #taps, 1, -1 do
    local e = taps[i]
    out[#out + 1] = { text = os.date("%H:%M", e.t) .. " " .. tapLabel(e) }
  end
  return out
end

-- actions --------------------------------------------------------------

function M.isShotPaused() return shotPaused end

-- nap gating: open nap, no activity since it began, under napMaxSeconds old
function M.isNapping()
  local ok, res = pcall(function()
    return core.napActive(readEvents(), store.read(today(), "activity"), os.time(),
      config.ignoredFocusBundles, config.napMaxSeconds)
  end)
  return ok and res
end

function M.inMeeting()
  local ok, res = pcall(function()
    return core.toggleActive(readEvents(), "meeting", os.time(), config.meetingMaxSeconds)
  end)
  return ok and res == true
end

function M.isReading()
  local ok, res = pcall(function()
    return core.toggleActive(readEvents(), "reading", os.time(), config.readingMaxSeconds)
  end)
  return ok and res == true
end

function M.refresh()
  local ok, err = pcall(function()
    if menubar then local events = readEvents()
      menubar:setTitle(M._title(core.counts(events), core.napState(events) == "sleeping")) end
  end)
  if not ok then print("[daylog] ui refresh failed: " .. tostring(err)) end
end

function M._toggleEndMsg(label, startT, now)
  local msg = label .. " " .. math.floor((now - startT) / 60 + 0.5) .. " 分钟"
  if now - startT >= config.meetingMaxSeconds then
    msg = msg .. "（超过 " .. math.floor(config.meetingMaxSeconds / 3600) .. " 小时，可能忘了结束）"
  end
  return msg
end

function M.tap(kind, via)
  local k = config.kinds[kind]
  if not k then return end
  local clock = hs.timer.secondsSinceEpoch()
  local accept, now = M._debounce(lastTap, kind, clock, os.time())
  if not accept then return end
  local events = readEvents()
  local rec = { type = "tap", kind = kind }
  local msg = "已记录 " .. k.label .. " " .. hhmm(now)
  if kind == "nap" then
    local state, startT = core.napState(events)
    if state == "done" then
      hs.alert.show("今天已经记过午睡了", 1)
      return
    elseif state == "sleeping" then
      rec.phase = "end"
      msg = "午睡 " .. math.floor((now - startT) / 60 + 0.5) .. " 分钟"
    else
      rec.phase = "start"
      msg = "开始午睡 " .. hhmm(now)
    end
  elseif k.toggle then
    local state, startT = core.toggleState(events, kind)
    if state == "running" then
      rec.phase = "end"
      msg = M._toggleEndMsg(k.label, startT, now)
    else
      rec.phase = "start"
      msg = "开始" .. k.label .. " " .. hhmm(now)
    end
  elseif k.once then
    local done = core.onceDone(events, kind)
    if done then
      hs.alert.show("今天已经记过" .. k.label .. "了（" .. hhmm(done) .. "）", 1)
      return
    end
  end
  if via then rec.via = via end
  local ok, err = store.append(today(), "events", core.makeRecord(now, rec))
  if not ok then
    print("[daylog] tap write failed: " .. tostring(err))
    hs.alert.show("记录失败", 1)
    return
  end
  lastTap = { clock = clock, sec = now, kind = kind }
  hs.alert.show(msg, 1)
  local cbOk, cbErr = pcall(onTapCb, kind, rec.phase)
  if not cbOk then print("[daylog] onTap failed: " .. tostring(cbErr)) end
  M.refresh()
end

function M.undo()
  local target = core.lastUndoTarget(readEvents())
  if not target then
    hs.alert.show("没有可撤销的记录", 1)
    return
  end
  local undone
  for _, e in ipairs(core.effectiveTaps(readEvents())) do
    if e.ts == target then undone = e end
  end
  local ok, err = store.append(today(), "events",
    core.makeRecord(os.time(), { type = "undo", target_ts = target }))
  if not ok then
    print("[daylog] undo write failed: " .. tostring(err))
    hs.alert.show("撤销失败", 1)
  elseif undone then
    hs.alert.show("已撤销 " .. tapLabel(undone) .. " " .. hhmm(undone.t), 1)
  end
  M.refresh()
end

local function setPaused(p)
  shotPaused = p
  if pauseTimer then pauseTimer:stop(); pauseTimer = nil end
  if p then pauseTimer = hs.timer.doAfter(PAUSE_SECONDS, function()
    shotPaused = false
    pauseTimer = nil
  end) end
end

local function showPicker()
  if not chooser then
    chooser = hs.chooser.new(function(choice)
      if choice and choice.kind then
        local ok, err = pcall(M.tap, choice.kind, "picker")
        if not ok then print("[daylog] picker tap failed: " .. tostring(err)) end
      end
    end)
    chooser:searchSubText(true)
  end
  chooser:choices(M._pickerChoices(readEvents()))
  chooser:show()
end

local function buildMenu()
  local events = readEvents()
  local menu = {}
  local function wire(items)
    for _, it in ipairs(items) do
      if it.kind then
        local kind = it.kind
        it.fn = function() M.tap(kind, "menu") end
      elseif it.menu then wire(it.menu) end
    end
    return items
  end
  for _, it in ipairs(wire(M._menuItems(events))) do menu[#menu + 1] = it end
  menu[#menu + 1] = { title = "-" }
  menu[#menu + 1] = { title = "撤销上一条", fn = M.undo }
  local recs = M._recordList(events)
  local sub = {}
  for _, r in ipairs(recs) do sub[#sub + 1] = { title = r.text, disabled = true } end
  if #sub == 0 then sub[1] = { title = "（还没有记录）", disabled = true } end
  menu[#menu + 1] = { title = "今天的记录", menu = sub }
  menu[#menu + 1] = {
    title = shotPaused and "恢复截图" or "暂停截图 1 小时",
    fn = function() setPaused(not shotPaused) end,
  }
  menu[#menu + 1] = { title = "-" }
  local summary = require("daylog.summary")
  menu[#menu + 1] = { title = "📖 打开今天的小结", fn = summary.openToday }
  menu[#menu + 1] = { title = "✏️ 写今天的日记", fn = summary.editToday }
  menu[#menu + 1] = { title = "📂 打开小结文件夹", fn = summary.openFolder }
  menu[#menu + 1] = { title = "打开数据文件夹", fn = function()
    local d = store.dayDir(today())
    if d then hs.open(d) end
  end }
  return menu
end

function M.start(onTap)
  onTapCb = onTap or function() end
  for _, h in ipairs(hotkeys) do h:delete() end
  hotkeys = {}
  for _, kind in ipairs(config.kindOrder) do
    local k = config.kinds[kind]
    if k.hotkey then
      hotkeys[#hotkeys + 1] = hs.hotkey.bind(config.hotkeyMods, k.hotkey, function()
        local ok, err = pcall(M.tap, kind, "hotkey")
        if not ok then print("[daylog] hotkey failed: " .. tostring(err)) end
      end)
    end
  end
  if config.pickerHotkey then
    hotkeys[#hotkeys + 1] = hs.hotkey.bind(config.hotkeyMods, config.pickerHotkey, function()
      local ok, err = pcall(showPicker)
      if not ok then print("[daylog] picker failed: " .. tostring(err)) end
    end)
  end
  if not menubar then menubar = hs.menubar.new() end
  if menubar then
    menubar:setMenu(function()
      local ok, res = pcall(buildMenu)
      if ok then return res end
      print("[daylog] menu build failed: " .. tostring(res))
      return {}
    end)
  else
    print("[daylog] menubar unavailable; hotkeys still active")
  end
  if refreshTimer then refreshTimer:stop() end
  refreshTimer = hs.timer.doEvery(60, M.refresh)
  M.refresh()
end

return M
