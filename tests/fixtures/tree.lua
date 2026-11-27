local function invoke()
  local endpoint = "local state"
  local result = endpoint .. " result"
  local function nested()
    return result
  end
  return nested()
end

return invoke
