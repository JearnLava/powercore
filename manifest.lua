-- Dateiliste fuer den Installer. Pfade relativ zum Repository-Root.
-- Jedes Geraet bekommt "common" plus die Dateien seines Profils.
return {
  version = "1.0.0",

  common = {
    "core/startup.lua",
    "core/kernel.lua",
    "core/logger.lua",
    "libraries/config.lua",
    "libraries/validation.lua",
    "libraries/network.lua",
    "protocol/pcrp.lua",
  },

  profiles = {
    GENERATOR = {},  -- Phase 4: devices/generator/...
    HALL      = {},  -- Phase 5: devices/hall/...
    SCADA     = {},  -- Phase 6: devices/scada/...
  },
}
