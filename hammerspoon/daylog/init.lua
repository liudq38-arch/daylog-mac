local M = {}

function M.start()
  local ok, err = pcall(function()
    local reminders = require("daylog.reminders")
    require("daylog.ui").start(reminders.onTap)
    require("daylog.tracker").start()
    reminders.start()
    require("daylog.summary").start()
    print("[daylog] started")
  end)
  if not ok then print("[daylog] start failed: " .. tostring(err)) end
end

return M
