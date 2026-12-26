-- Lenovo Y900 (TB522FU) BOE NT36536E 3840x2560 Dual-DSI monitor override.
-- Loaded after Omarchy's defaults (default/hypr/monitors.lua).
-- Verify the exact connector name on-device with: hyprctl monitors all

-- Disable the monitor panel's saved override only if you want this file to win always.
-- omarchy_monitor_panel_settings = false

-- 2.5x gives ~1536x1024 logical workspace (comfortable for magnetic keyboard + productivity).
-- Switch to scale = 3 for ~1280x853 if you prefer larger UI elements.
hl.monitor({
  output = "DSI-1",
  mode = "3840x2560@120",
  position = "0x0",
  scale = 2.5,
})

-- GTK / XWayland integer scale factor (use "2" for scale = 2.5, or "3" for scale = 3).
hl.env("GDK_SCALE", "2")
