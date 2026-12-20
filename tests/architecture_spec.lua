--- Enforces the dependency rules in ARCHITECTURE.md.
local ALLOWED = {
  surfaces = { "surfaces", "core", "util" },
  core = { "core", "util" },
  backends = { "util" },
  editor = { "editor", "core", "util" },
  util = { "util" },
}

describe("architecture", function()
  it("only has dependencies the design allows", function()
    local root = vim.fn.getcwd() .. "/lua/tandem/"
    local broken, checked = {}, 0
    for _, path in ipairs(vim.fn.glob(root .. "**/*.lua", true, true)) do
      local file = path:sub(#root + 1)
      local layer = file:match("^([^/]+)/")
      if layer then -- init.lua wires everything together, so it may see everything
        checked = checked + 1
        assert(ALLOWED[layer], "unknown layer: " .. layer)
        for target in table.concat(vim.fn.readfile(path), "\n"):gmatch("require%(?%s*[\"']tandem([%w_.]*)") do
          local to = target:match("^%.([%w_]+)")
          -- A backend may be split into files, but must not use another backend.
          local own = layer == "backends" and target:match("^%.backends%.([%w_]+)") == file:match("^backends/([%w_]+)")
          if not own and not vim.tbl_contains(ALLOWED[layer], to) then
            broken[#broken + 1] = ("%s requires tandem%s"):format(file, target)
          end
        end
      end
    end
    assert.is_true(checked >= 4)
    assert.same({}, broken)
  end)
end)
