-- Mini test runner. Run via:
--   ~/.hammerspoon/daylog/tests/run.sh
-- Test files call test(name, fn) and use eq(actual, expected, msg).
local home = os.getenv("HOME")
local base = home .. "/.hammerspoon"
local extra = base .. "/?.lua;" .. base .. "/?/init.lua;"
if not package.path:find(base .. "/?.lua", 1, true) then
  package.path = extra .. package.path
end

-- reload daylog modules fresh on every run
for name in pairs(package.loaded) do
  if name == "daylog" or name:sub(1, 7) == "daylog." then
    package.loaded[name] = nil
  end
end

local tests = {}

function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end

local function show(v) return type(v) == "string" and string.format("%q", v) or tostring(v) end

local function deepEq(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= "table" then return a == b end
  for k, v in pairs(a) do if not deepEq(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

function eq(actual, expected, msg)
  if not deepEq(actual, expected) then
    error((msg and (msg .. ": ") or "") .. "expected " .. show(expected) .. ", got " .. show(actual), 2)
  end
end

function truthy(v, msg)
  if not v then error(msg or "expected truthy value", 2) end
end

-- test files (later tasks append their dofile lines here)
local testFiles = { "test_core.lua", "test_store.lua", "test_ui.lua", "test_tracker.lua", "test_reminders.lua", "test_summary.lua" }
test("smoke: config loads", function()
  local cfg = require("daylog.config")
  eq(cfg.dayStartHour, 4)
  eq(cfg.root, home .. "/.daylog")
  eq(cfg.kinds.water.hotkey, "1")
end)

-- Output is collected and returned (not printed) so `hs -q` gets it in one
-- reply; printing many lines over ipc is what wedges the hs CLI.
local out = {}
local function emit(line) out[#out + 1] = line end

local fails = 0
for _, f in ipairs(testFiles) do
  local ok, err = pcall(dofile, base .. "/daylog/tests/" .. f)
  if not ok then
    fails = fails + 1
    tests[#tests + 1] = { name = f, fn = function() end }
    emit("FAIL: " .. f .. " " .. tostring(err))
  end
end
for _, t in ipairs(tests) do
  local ok, err = pcall(t.fn)
  if not ok then
    fails = fails + 1
    emit("FAIL: " .. t.name .. " " .. tostring(err))
  end
end
if fails == 0 then emit("ALL PASS (" .. #tests .. ")")
else emit("FAILED " .. fails .. "/" .. #tests) end
return table.concat(out, "\n")
