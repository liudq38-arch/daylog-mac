return {
  root = os.getenv("HOME") .. "/.daylog",
  dayStartHour = 4,
  hotkeyMods = { "alt" }, -- change here to rebind all kind hotkeys (hint text follows)
  kindOrder = { "water", "refill", "toilet", "breakfast", "lunch", "dinner", "tea", "nap" },
  kinds = {
    water     = { label = "喝水",   emoji = "💧", hotkey = "1" },
    refill    = { label = "接水",   emoji = "🚰", hotkey = "2" },
    toilet    = { label = "上厕所", emoji = "🚻", hotkey = "3" },
    breakfast = { label = "早饭",   emoji = "🥐", hotkey = "4", once = true },
    lunch     = { label = "午饭",   emoji = "🍱", hotkey = "5", once = true },
    dinner    = { label = "晚饭",   emoji = "🍽", hotkey = "6", once = true },
    tea       = { label = "下午茶", emoji = "🧋", hotkey = "7", once = true },
    nap       = { label = "午睡",   emoji = "😴", hotkey = "8" },
  },
  -- transient UI surfaces (banners, Spotlight...): never logged as app switches.
  -- Keep in sync with IGNORED_BUNDLES in tools/daystats.py.
  ignoredFocusBundles = {
    "com.apple.notificationcenterui", "com.apple.UserNotificationCenter",
    "com.apple.controlcenter", "com.apple.Spotlight", "com.better365.menubar",
  },
  napMaxSeconds = 3 * 3600, -- a nap with no end tap stops gating reminders after this
  excludedBundles = { "com.tencent.xinWeChat", "com.tencent.qq" },
  idleSeconds = 300,
  shotIntervalMin = 15,
  shotMaxWidth = 1280,
  shotKeepDays = 7,
  -- tap kinds that each count as one drink of water (keep in sync with WATER_KINDS in tools/daystats.py)
  countsAsWater = { "water", "refill" },
  water  = { interval = 30,  repeat_ = 30 },
  toilet = { interval = 120, repeat_ = 30 },
  meals = {
    lunch  = { at = "12:00", since = "10:30" },
    dinner = { at = "18:00", since = "16:30" },
  },
  remindHours = { 8, 23 },
  -- nightly summary files (written by the 22:45 scheduled task)
  summaryDir = os.getenv("HOME") .. "/Documents/每日记录",
  summaryNotifyAfter = "22:30", -- notify once when tonight's file is written after this
}
