local M = {}

function M.start()
  local ok, err = pcall(function()
    local reminders = require("daylog.reminders")
    local summary = require("daylog.summary")
    require("daylog.ui").start(function(kind, phase)
      reminders.onTap(kind, phase)
      summary.refreshToday()
    end)
    require("daylog.tracker").start()
    reminders.start()
    summary.start()
    print("[daylog] started")
  end)
  if not ok then print("[daylog] start failed: " .. tostring(err)) end
end

return M
