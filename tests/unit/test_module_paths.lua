-- tests/unit/test_module_paths.lua
-- Every module named in the code and the tests points to a file that exists (#439).
-- Many requires sit inside functions, so a wrong path there would otherwise only fail
-- in game, when that code runs. Starts at the scripts MQ runs and follows each name.
local M = {}

function M.run(TH)
    TH.setSuite('test_module_paths')

    local queue, seen, scanned, missing = {}, {}, 0, {}
    local function add(name, from)
        if seen[name] then return end
        seen[name] = true
        queue[#queue + 1] = { name = name, from = from }
    end
    local function exists(name) return package.searchpath(name, package.path) end

    add('init', 'start'); add('tests.run_tests', 'start'); add('tests.live', 'start')
    local i = 1
    while queue[i] do
        local name, from = queue[i].name, queue[i].from
        i = i + 1
        local path = exists(name)
        local f = path and io.open(path, 'r')
        if f then
            local text = f:read('*a')
            f:close()
            scanned = scanned + 1
            -- Names in quotes: require, package.loaded, clearModules. One ending in a dot or _
            -- is a prefix that code adds to, not a module.
            for _, root in ipairs({ 'modules', 'tests' }) do
                for found in text:gmatch('[\'"](' .. root .. '%.[%w_%.]*%w)[\'"]') do add(found, name) end
            end
            -- File paths in comments.
            for found in text:gmatch('modules/([%w_/]+)%.lua') do
                add('modules.' .. found:gsub('/', '.'), name)
            end
        else
            missing[#missing + 1] = name .. ' (named in ' .. from .. ')'
        end
    end

    TH.assert_eq(table.concat(missing, ', '), '', 'every module name points to a file')
    TH.assert_true(seen['modules.core.state'] and seen['modules.combat.fight'] and seen['modules.ui.status'] or false,
        'the scan reached the modules')
    TH.assert_true(scanned > 100, 'the scan reached most files: ' .. scanned)
end

return M
