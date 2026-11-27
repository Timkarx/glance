local M = {}

function M.is_test(path)
  if type(path) ~= "string" then return false end
  local normalized = "/" .. path:lower():gsub("\\", "/") .. "/"
  for _, directory in ipairs({ "test", "tests", "__tests__", "spec", "specs", "e2e" }) do
    if normalized:find("/" .. directory .. "/", 1, true) then return true end
  end
  local name = path:lower():gsub("\\", "/"):match("([^/]+)$") or ""
  return name:match("%.test%.[^.]+$") ~= nil
    or name:match("%.spec%.[^.]+$") ~= nil
    or name:match("^test_") ~= nil
    or name:match("^spec_") ~= nil
    or name:match("_test%.[^.]+$") ~= nil
    or name:match("_spec%.[^.]+$") ~= nil
end

return M
