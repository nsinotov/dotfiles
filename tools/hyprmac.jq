# ===========================================
# HyprMac — Tiling Window Manager for macOS
# ===========================================
# Docs: https://hyprmac.app
# Config keys: https://github.com/zacharytgray/HyprMac/blob/main/docs/keybinds-and-actions.md
#
# HyprMac reads one JSON file and has no comment syntax, so the config is
# written as this jq program. install.sh evaluates it, merges
# ~/.config/dotfiles/hyprmac.local.json over the result and links it read-only
# as ~/Library/Application Support/HyprMac/config.json. HyprMac picks up
# a new file within two seconds; changes made in its Settings window last only
# until that next reload. Re-run install.sh after editing this file.
#
# HyprMac is kept stock: its own keys (Hypr is Caps Lock), gaps and look.
# Only the floating apps below are added; personal taste goes into
# hyprmac.local.json.

# ------------------------------------
# Helpers
# ------------------------------------

# merge($base; $local) — objects merge key by key, arrays are appended,
# anything else is replaced by the local value
def merge($base; $local):
  if ($base | type) == "object" and ($local | type) == "object" then
    reduce ($local | keys_unsorted[]) as $key ($base;
      .[$key] = (if has($key) then merge(.[$key]; $local[$key]) else $local[$key] end))
  elif ($base | type) == "array" and ($local | type) == "array" then
    $base + $local
  else
    $local
  end;

# ------------------------------------
# Config
# ------------------------------------

{
  # ---- Keys HyprMac requires in the file, at its own defaults ----
  version: 2,       # schema version
  enabled: true,    # tiling is on
  gapSize: 8,       # px between windows
  outerPadding: 8,  # px to the screen edges
  keybinds: [],     # none of our own: HyprMac adds all its built-in binds

  # On in a fresh HyprMac install; a config file without the key turns it
  # off, and Caps Lock (the Hypr key) could no longer be switched on
  doubleTapHyprTogglesCapsLock: true,

  # ---- Float rules: apps that are never tiled ----
  # The same apps as in aerospace.toml, plus HyprMac's default FaceTime
  excludedBundleIDs: [
    "com.apple.finder",
    "com.apple.systempreferences",
    "com.apple.ActivityMonitor",
    "com.apple.calculator",
    "com.apple.archiveutility",
    "com.apple.FaceTime"
  ]
}

# ------------------------------------
# Local additions (~/.config/dotfiles/hyprmac.local.json)
# ------------------------------------
# $local is that file as a one-element array, or empty without the file

| merge(.; $local[0] // {})
| .excludedBundleIDs |= unique
