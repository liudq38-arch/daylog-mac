local tracker = require("daylog.tracker")
local config = require("daylog.config")
local ex = config.excludedBundles

local function st(over)
  local s = { active = true, paused = false, napping = false, frontBundle = "com.google.Chrome" }
  for k, v in pairs(over or {}) do s[k] = v end
  return s
end

test("tracker shouldShoot: ordinary bundles shoot", function()
  local ok = tracker._shouldShoot(st(), ex)
  eq(ok, true)
end)

test("tracker shouldShoot: excluded frontmost skips; behind does not", function()
  local ok, why = tracker._shouldShoot(st({ frontBundle = "com.tencent.xinWeChat" }), ex)
  eq(ok, false); truthy(why)
  eq((tracker._shouldShoot(st({ frontBundle = "com.tencent.qq" }), ex)), false)
  -- WeChat only visible behind: input carries just the front bundle, so shoot
  eq((tracker._shouldShoot(st({ frontBundle = "com.google.Chrome", visibleBundles = { "com.tencent.xinWeChat" } }), ex)), true)
  eq((tracker._shouldShoot(st({ frontBundle = nil }), ex)), true)
end)

test("tracker shouldShoot: paused / inactive / napping skip", function()
  eq((tracker._shouldShoot(st({ paused = true }), ex)), false)
  eq((tracker._shouldShoot(st({ active = false }), ex)), false)
  eq((tracker._shouldShoot(st({ napping = true }), ex)), false)
end)

test("config.ignoredFocusBundles lists the transient UI bundles", function()
  local core = require("daylog.core")
  for _, b in ipairs({ "com.apple.notificationcenterui", "com.apple.UserNotificationCenter",
    "com.apple.controlcenter", "com.apple.Spotlight", "com.better365.menubar" }) do
    eq(core.isExcluded(b, config.ignoredFocusBundles), true, b)
  end
  eq(core.isExcluded("com.google.Chrome", config.ignoredFocusBundles), false)
end)
