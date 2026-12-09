-- store.lua: directories, JSONL read/write, screenshot cleanup.
-- May use hs.*; errors never throw out of append.
local config = require("daylog.config")

local M = {}
local root = config.root

function M.setRoot(path) root = path end

local function ensureDir(path)
  if hs.fs.attributes(path) then return true end
  local ok, err = hs.fs.mkdir(path)
  if not ok and not hs.fs.attributes(path) then return false, err end
  return true
end

local function ensureDayDir(dayKey)
  local dir = root .. "/" .. dayKey
  for _, p in ipairs({ root, dir, dir .. "/shots" }) do
    local ok, err = ensureDir(p)
    if not ok then return nil, "mkdir " .. p .. ": " .. tostring(err) end
  end
  return dir
end

function M.dayDir(dayKey)
  ensureDayDir(dayKey)
  return root .. "/" .. dayKey
end

function M.append(dayKey, name, record)
  local ok, res, err = pcall(function()
    local dir, derr = ensureDayDir(dayKey)
    if not dir then return false, derr end
    local line = hs.json.encode(record)
    if not line then return false, "encode failed" end
    local f, ferr = io.open(dir .. "/" .. name .. ".jsonl", "a")
    if not f then return false, ferr end
    local wok, werr = f:write(line, "\n")
    f:close()
    if not wok then return false, werr end
    return true
  end)
  if not ok then res, err = false, res end
  if not res then
    err = tostring(err)
    print("[daylog] store.append failed: " .. err)
    return false, err
  end
  return true
end

function M.read(dayKey, name)
  local out = {}
  local f = io.open(root .. "/" .. dayKey .. "/" .. name .. ".jsonl", "r")
  if not f then return out end
  for line in f:lines() do
    if line:match("^%s*{.*}%s*$") then
      local ok, rec = pcall(hs.json.decode, line)
      if ok and type(rec) == "table" then out[#out + 1] = rec end
    end
  end
  f:close()
  return out
end

local function removeTree(dir)
  for name in hs.fs.dir(dir) do
    if name ~= "." and name ~= ".." then os.remove(dir .. "/" .. name) end
  end
  os.remove(dir)
end

function M.cleanupShots(now, keepDays)
  local deleted = 0
  if not hs.fs.attributes(root) then return 0 end
  for name in hs.fs.dir(root) do
    local y, m, d = name:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if y then
      local noon = os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 })
      local shots = root .. "/" .. name .. "/shots"
      if now - noon > keepDays * 86400 and hs.fs.attributes(shots) then
        removeTree(shots)
        deleted = deleted + 1
      end
    end
  end
  return deleted
end

return M
