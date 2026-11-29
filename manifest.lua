-- Dateiliste fuer den Installer. Pfade relativ zum Repository-Root.
-- Jedes Geraet bekommt "common" plus die Dateien seines Profils.
return {
  version = "1.1.0",

  common = {
    "core/startup.lua",
    "core/kernel.lua",
    "core/logger.lua",
    "libraries/config.lua",
    "libraries/validation.lua",
    "libraries/network.lua",
    "protocol/pcrp.lua",
    "services/updates.lua",
  },

  profiles = {
    GENERATOR = {
      "devices/generator/main.lua",
      "devices/generator/drivers/simulated.lua",
    },
    HALL      = {
      "devices/hall/main.lua",
    },
    SCADA     = {},  -- Phase 6: devices/scada/...
  },
}
