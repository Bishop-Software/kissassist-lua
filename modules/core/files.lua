-- files.lua - list the files in a folder.
-- Asks Windows directly through LuaJIT's ffi. 'dir' through io.popen starts a command
-- prompt, and the whole game waits for it (about 0.3-0.5 s each), so it's only the fallback.
local Files = {}

local _ffi  -- nil = not set up yet, false = not available

local function setup()
    local ok, ffi = pcall(require, 'ffi')
    if not ok then return false end
    -- Names of our own (__asm__ gives the real ones): other code may have defined the
    -- Windows names differently. pcall: a second load of this file defines them again.
    pcall(ffi.cdef, [[
        typedef struct {
            uint32_t attributes, times[6], size[2], reserved[2];
            char name[260];
            char shortName[14];
        } KissAssistFindData;
        void* KissAssistFindFirst(const char* pattern, void* data) __asm__("FindFirstFileA");
        int KissAssistFindNext(void* handle, void* data) __asm__("FindNextFileA");
        int KissAssistFindClose(void* handle) __asm__("FindClose");
    ]])
    -- Not on Windows: the function isn't there
    local found = pcall(function() return ffi.C.KissAssistFindFirst end)
    return found and ffi
end

-- The names from Windows, or nil when ffi can't be used.
function Files.native(path)
    if _ffi == nil then _ffi = setup() end
    local ffi = _ffi
    if not ffi then return nil end
    local ok, names = pcall(function()
        local out  = {}
        local data = ffi.new('KissAssistFindData')
        local handle = ffi.C.KissAssistFindFirst(path, data)
        if ffi.cast('intptr_t', handle) == -1 then return out end  -- no match, or no such folder
        repeat
            local name = ffi.string(data.name)
            if name ~= '.' and name ~= '..' then out[#out + 1] = name end
        until ffi.C.KissAssistFindNext(handle, data) == 0
        ffi.C.KissAssistFindClose(handle)
        return out
    end)
    return ok and names or nil
end

-- The names from a command prompt.
function Files.dir(path)
    local out = {}
    local handle = io.popen(string.format('dir /b "%s" 2>nul', path))
    if not handle then return out end
    for line in handle:lines() do
        line = line:match('^%s*(.-)%s*$')
        if line ~= '' then out[#out + 1] = line end
    end
    handle:close()
    return out
end

-- The names in a folder that match a pattern (* and ?), without the folder.
function Files.list(folder, pattern)
    local path = folder:gsub('/', '\\') .. '\\' .. pattern
    return Files.native(path) or Files.dir(path)
end

return Files
