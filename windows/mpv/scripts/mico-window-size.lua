-- Opens every file in a window of the size you last left mpv at, instead of
-- the file's own resolution (from ~/.mico, windows/mpv). Fullscreen and
-- maximized sizes aren't remembered.
local path = mp.command_native({ "expand-path", "~~/mico-window-size" })

local f = io.open(path, "r")
if f then
  local size = f:read("*l")
  f:close()
  if size and size:match("^%d+x%d+$") then
    mp.set_property("geometry", size)
  end
end

local last
mp.observe_property("osd-dimensions", "native", function(_, d)
  if not d or mp.get_property_bool("fullscreen") or mp.get_property_bool("window-maximized") then return end
  if d.w > 100 and d.h > 100 then last = string.format("%dx%d", d.w, d.h) end
end)

mp.register_event("shutdown", function()
  if not last then return end
  local out = io.open(path, "w")
  if out then
    out:write(last, "\n")
    out:close()
  end
end)
