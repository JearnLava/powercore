-- POWERCORE Startpunkt: wird von /startup.lua aufgerufen
package.path = "/powercore/?.lua;" .. package.path

local config     = require("libraries.config")
local validation = require("libraries.validation")
local logger     = require("core.logger")
local kernel     = require("core.kernel")

local cfg = config.loadDevice()
local ok, err = validation.checkConfig(cfg)
if not ok then
  term.setTextColor(colors.red)
  print("[POWERCORE] Konfiguration ungueltig: " .. tostring(err))
  print("Installer erneut ausfuehren, um das Geraet neu einzurichten.")
  return
end

logger.init(cfg.deviceId)
logger.info("POWERCORE " .. tostring(cfg.version) .. " gestartet")
logger.info(("Typ: %s | Name: %s | CC-ID: %d"):format(cfg.deviceType, cfg.name, os.getComputerID()))

-- Fehler im Kernel duerfen den Computer nicht in der Shell stranden lassen
while true do
  local runOk, runErr = pcall(kernel.run, cfg)
  if runOk then break end
  -- Strg+T (Terminated) soll POWERCORE wirklich beenden und nicht neu starten
  if tostring(runErr):find("Terminated", 1, true) then
    logger.info("Beendet (Strg+T). Mit 'reboot' neu starten.")
    return
  end
  logger.error("Kernel abgestuerzt: " .. tostring(runErr))
  logger.info("Neustart in 5 s ...")
  sleep(5)
end
