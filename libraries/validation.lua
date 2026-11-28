-- powercore.validation: Kennungen und Konfigurationen pruefen
local M = {}

M.PATTERNS = {
  GENERATOR = "^G%u%-%d%d$",    -- GA-01
  HALL      = "^GW%u%-%d%d$",   -- GWA-01
  SCADA     = "^KWS%-%d%d$",    -- KWS-01
}

--- Prueft, ob eine Kennung zum Geraetetyp passt.
function M.isValidId(deviceType, id)
  local p = M.PATTERNS[deviceType]
  return p ~= nil and type(id) == "string" and id:match(p) ~= nil
end

--- Leitet aus einer Generator- oder Hallenkennung den Hallenbuchstaben ab.
function M.hallOf(id)
  return id:match("^GW(%u)%-") or id:match("^G(%u)%-")
end

--- Prueft eine geladene device.cfg. Gibt ok, fehlermeldung zurueck.
function M.checkConfig(cfg)
  if type(cfg) ~= "table" then return false, "Konfiguration fehlt" end
  if not M.PATTERNS[cfg.deviceType] then return false, "Unbekannter Geraetetyp" end
  if not M.isValidId(cfg.deviceType, cfg.deviceId) then
    return false, "Kennung passt nicht zum Typ: " .. tostring(cfg.deviceId)
  end
  if cfg.deviceType ~= "SCADA" and type(cfg.parent) ~= "string" then
    return false, "Uebergeordnetes Geraet fehlt"
  end
  return true
end

return M
