extension NeovimSession {
    /// Lua's `when_loaded(name, ready)`: calls `ready(module)` now if the
    /// module is loaded, otherwise the moment something first requires it,
    /// before the requirer sees it. Returns a function that stops waiting.
    static let whenLoadedScript = #"""
        local function when_loaded(name, ready)
          local loaded = package.loaded[name]
          if type(loaded) == 'table' then
            pcall(ready, loaded)
            return function() end
          end
          local live, before = true, package.preload[name]
          local function preload()
            package.preload[name] = before
            local module
            if before then
              module = before(name)
            else
              -- LuaJIT refuses a nested require of the module being loaded, so
              -- this runs the loaders after package.preload itself.
              local searchers, found, extra = package.loaders or package.searchers, nil, nil
              for index = 2, #searchers do
                found, extra = searchers[index](name)
                if type(found) == 'function' then break end
              end
              if type(found) ~= 'function' then error("module '" .. name .. "' not found") end
              module = found(name, extra)
            end
            if live and type(module) == 'table' then pcall(ready, module) end
            return module
          end
          package.preload[name] = preload
          return function()
            live = false
            if package.preload[name] == preload then package.preload[name] = before end
          end
        end
        """#
}
