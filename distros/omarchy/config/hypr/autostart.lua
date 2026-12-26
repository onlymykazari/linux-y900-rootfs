-- Lenovo Y900 (TB522FU) session autostart overrides for Omarchy (Hyprland Lua).
-- Loaded after default/hypr/autostart.lua.

local function executable_exists(path)
  local file = io.open(path, "r")
  if not file then
    return false
  end
  file:close()
  return true
end

hl.on("hyprland.start", function()
  -- Orientation-aware chassis volume keys (Hyprland IPC + PipeWire/wpctl).
  if executable_exists("/usr/local/libexec/tb522fu-sidekeys-hypr") then
    hl.exec_cmd("/usr/local/libexec/tb522fu-sidekeys-hypr")
  end

  -- Note: manage persistent Y900 daemons via systemd user units instead of
  -- exec_cmd so they cleanly restart and respect session teardown:
  --   systemctl --user enable --now tb522fu-ambient.service
  --   systemctl --user enable --now y900-stockdax.service
  --   systemctl --user enable --now tb522fu-keyboard-light.service
end)
