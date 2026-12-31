local M = {}

function M.format_greeting(user)
  if not user or user == "" then
    return "Hello, world!"
  end
  return string.format("Hello, %s!", user)
end

function M.filter_active(items)
  local active = {}
  for _, item in ipairs(items) do
    if item.active then
      table.insert(active, item)
    end
  end
  return active
end

return M
