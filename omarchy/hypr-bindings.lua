-- Keys on Omarchy (modules: omarchy, keyboard-ua-ru), loaded by the include line in
-- ~/.config/hypr/bindings.lua. Super+I, Omarchy's own key for this, keeps working.
o.rebind("CTRL + SPACE", "Switch input language", "omarchy-input-method cycle")

-- Dictation on Right Alt. Omarchy starts it at once unless it finds AltGr on that
-- key; in ua_ru the key stays Alt but types letters, so a ё would start a recording.
-- Bound again as in default/hypr/bindings/dictation.lua for AltGr: it starts only
-- when the key is held alone past the repeat delay, and the key is not swallowed.
if o.dictation_installed and o.bind_hold and o.dictation_installed() then
  hl.unbind("ALT + Alt_R") -- both halves, press and release
  o.bind_hold("ALT + Alt_R", "Start dictation (push-to-talk)", "omarchy-dictation start",
    "Stop dictation (push-to-talk)", "omarchy-dictation stop",
    { ignore_mods = true, long_press = true, non_consuming = true })
end
