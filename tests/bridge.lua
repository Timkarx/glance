vim.opt.runtimepath:append(vim.fn.getcwd())
local transport = require("glance.transport")
local root = vim.fn.getcwd()
local status, err
transport.request(root, "status", {}, function(output, problem)
  status, err = output, problem
end)
assert(vim.wait(30000, function() return status or err end), "Bridge did not respond")
assert(status and status.version == 1 and status.directory == root, err)
local sessions
transport.request(root, "sessionsList", {}, function(output, problem)
  sessions, err = output, problem
end)
assert(vim.wait(30000, function() return sessions or err end), "Session list did not respond")
assert(sessions and type(sessions.sessions) == "table", err)
print("glance bridge test passed")
