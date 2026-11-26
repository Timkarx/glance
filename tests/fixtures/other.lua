local function remote()
  local function nested()
    return 42
  end
  return nested()
end

return remote
