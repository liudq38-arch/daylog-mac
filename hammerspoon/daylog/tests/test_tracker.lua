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

test("tracker stitchLayout: screens left to right, each scaled to the same width", function()
  local frames = {
    { x = 1440, y = -200, w = 1920, h = 1080 }, -- external, right of the laptop
    { x = 0, y = 0, w = 1440, h = 900 },        -- laptop
  }
  local order, rects, W, H = tracker._stitchLayout(frames, 1280)
  eq(order[1], 2); eq(order[2], 1)
  eq(rects[1].x, 0); eq(rects[1].h, 800)
  eq(rects[2].x, 1280); eq(rects[2].h, 720)
  eq(W, 2560); eq(H, 800)
end)

test("tracker stitchLayout: stacked screens order top to bottom", function()
  local order = tracker._stitchLayout({ { x = 0, y = 900, w = 1440, h = 900 }, { x = 0, y = -1080, w = 1920, h = 1080 } }, 1280)
  eq(order[1], 2); eq(order[2], 1)
end)

test("tracker shouldShoot: WeChat/QQ in front are shot with the default config", function()
  eq((tracker._shouldShoot(st({ frontBundle = "com.tencent.xinWeChat" }), config.shotExcludedBundles)), true)
  eq((tracker._shouldShoot(st({ frontBundle = "com.tencent.qq" }), config.shotExcludedBundles)), true)
end)

test("tracker firstActivity: earliest activity record, skipping away and ignored records", function()
  local ign = config.ignoredFocusBundles
  local recs = {
    { type = "idle_start", t = 100 }, { type = "focus", bundle = "com.apple.Spotlight", t = 110 },
    { type = "unlock", t = 120 }, { type = "focus", bundle = "com.google.Chrome", t = 130 },
  }
  eq(tracker._firstActivity(recs, ign), 120)
  eq(tracker._firstActivity({ { type = "lock", t = 5 } }, ign), nil)
  eq(tracker._firstActivity({}, ign), nil)
end)
