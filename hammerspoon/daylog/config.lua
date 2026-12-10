return {
  root = os.getenv("HOME") .. "/.daylog",
  dayStartHour = 4,
  hotkeyMods = { "alt" }, -- change here to rebind all kind hotkeys (hint text follows)
  kindOrder = { "water", "refill", "toilet", "breakfast", "lunch", "dinner", "tea", "nap",
    "stand", "stretch", "exercise", "coffee", "snack", "meds", "meeting", "reading" },
  kinds = {
    water     = { label = "喝水",   emoji = "💧", hotkey = "1", pinyin = "heshui" },
    refill    = { label = "接水",   emoji = "🚰", hotkey = "2", pinyin = "jieshui" },
    toilet    = { label = "上厕所", emoji = "🚻", hotkey = "3", pinyin = "cesuo" },
    breakfast = { label = "早饭",   emoji = "🥐", hotkey = "4", once = true, pinyin = "zaofan" },
    lunch     = { label = "午饭",   emoji = "🍱", hotkey = "5", once = true, pinyin = "wufan" },
    dinner    = { label = "晚饭",   emoji = "🍽", hotkey = "6", once = true, pinyin = "wanfan" },
    tea       = { label = "下午茶", emoji = "🧋", hotkey = "7", once = true, pinyin = "xiawucha" },
    nap       = { label = "午睡",   emoji = "😴", hotkey = "8", pinyin = "wushui" },
    stand     = { label = "站立",   emoji = "🧍", hotkey = "9", pinyin = "zhanli" },
    stretch   = { label = "拉伸",   emoji = "🤸", pinyin = "lashen" },
    exercise  = { label = "运动",   emoji = "🚶", toggle = true, pinyin = "yundong sanbu" },
    coffee    = { label = "咖啡",   emoji = "☕", pinyin = "kafei" },
    snack     = { label = "零食",   emoji = "🍪", pinyin = "lingshi" },
    meds      = { label = "吃药",   emoji = "💊", once = true, pinyin = "chiyao" },
    meeting   = { label = "开会",   emoji = "📞", toggle = true, pinyin = "kaihui tonghua" },
    -- at the computer without touching it: idle is not away, reminders keep coming (with sound)
    reading   = { label = "看书",   emoji = "📖", toggle = true, pinyin = "kanshu yuedu" },
  },
  pickerHotkey = "`", -- the ~ key (left of 1); opens the quick action picker (with hotkeyMods)
  -- menu layout: kind key | "-" separator | { label, kinds } submenu
  menuLayout = {
    "water", "refill", "toilet", "stand", "-",
    { label = "🍽 吃饭", kinds = { "breakfast", "lunch", "dinner", "tea" } },
    { label = "🏃 活动", kinds = { "stretch", "exercise" } },
    { label = "☕ 吃喝", kinds = { "coffee", "snack", "meds" } },
    "meeting", "reading", "nap",
  },
  -- transient UI surfaces (banners, Spotlight...): never logged as app switches.
  -- Keep in sync with IGNORED_BUNDLES in tools/daystats.py.
  ignoredFocusBundles = {
    "com.apple.notificationcenterui", "com.apple.UserNotificationCenter",
    "com.apple.controlcenter", "com.apple.Spotlight", "com.better365.menubar",
  },
  napMaxSeconds = 3 * 3600, -- a nap with no end tap stops gating reminders after this
  meetingMaxSeconds = 3 * 3600, -- a meeting with no end tap stops gating reminders after this
  -- reading with no end tap stops counting after this; keep in sync with READING_MAX_SECONDS in tools/daystats.py
  readingMaxSeconds = 3 * 3600,
  excludedBundles = { "com.tencent.xinWeChat", "com.tencent.qq" }, -- window titles not recorded
  shotExcludedBundles = {}, -- no screenshot while one of these is in front (WeChat/QQ allowed since 2026-12-10)
  idleSeconds = 300,
  shotIntervalMin = 10,
  shotMaxWidth = 1280, -- per screen
  shotAllScreens = true, -- with 2+ screens, put all of them side by side in one picture
  shotKeepDays = 7,
  -- tap kinds that each count as one drink of water (keep in sync with WATER_KINDS in tools/daystats.py)
  countsAsWater = { "water", "refill" },
  water  = { interval = 30,  repeat_ = 30 },
  toilet = { interval = 120, repeat_ = 30 },
  stand = { interval = 50, repeat_ = 20, resetKinds = { "stand", "toilet", "refill", "stretch", "exercise" },
    afterToiletMin = 10,
    -- coming back after at least this long away (idle / lock / sleep) also counts as having got up;
    -- keep in sync with STAND_AWAY_BREAK_MIN in tools/daystats.py
    awayBreakMin = 15 },
  meds = { at = "21:00" },
  meals = {
    lunch  = { at = "12:00", since = "10:30" },
    dinner = { at = "18:00", since = "16:30" },
  },
  remindHours = { 8, 23 },
  -- nightly summary files (written by the 22:45 scheduled task)
  summaryDir = os.getenv("HOME") .. "/Documents/每日记录",
  summaryNotifyAfter = "22:30", -- notify once when tonight's file is written after this
  python = "/usr/bin/python3", -- renders <day>.html with tools/dayview.py
  viewRefreshMin = 2, -- re-render today's open page this often (taps re-render right away)
}
