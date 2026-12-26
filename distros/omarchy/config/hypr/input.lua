-- Lenovo Y900 (TB522FU) magnetic keyboard + touchpad input override.
-- Tuned for laptop-style (magnetic keyboard attached) primary usage.

hl.config({
  input = {
    kb_layout = "us",
    follow_mouse = 1,
    repeat_rate = 40,
    repeat_delay = 250,
    sensitivity = 0,

    touchpad = {
      natural_scroll = true,
      clickfinger_behavior = true,
      disable_while_typing = true,
      scroll_factor = 0.5,
    },
  },

  misc = {
    -- Keep DPMS wake-on-input enabled by default.
    -- Dual-DSI troubleshooting note (panel_novatek_nt36536 keep_panel_on=1):
    -- If waking from DPMS blank leaves a black or split screen during Phase 2,
    -- test disabling DPMS in hypridle or switching key_press_enables_dpms = false
    -- while debugging Aquamarine DRM atomic commits.
    key_press_enables_dpms = true,
    mouse_move_enables_dpms = true,
  },

  cursor = {
    -- Prevent frozen cursor plane after DPMS blank/wake on Qualcomm SM8750 DRM.
    no_hardware_cursors = true,
  },
})
