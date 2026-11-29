-- powercore.kernel: laedt je nach Geraetetyp das passende Modul.
-- Solange ein Geraetemodul (Phase 4-6) fehlt, laeuft der Diagnosemodus:
-- Das Geraet meldet sich per PCRP an, sendet Dummy-Status und beantwortet PING.
local logger  = require("core.logger")
local network = require("libraries.network")
local updater = require("libraries.updater")

local M = {}

local MODULES = {
  GENERATOR = "devices.generator.main",
  HALL      = "devices.hall.main",
  SCADA     = "devices.scada.main",
}

local function diagnostic(cfg)
  logger.warn("Diagnosemodus (Geraetemodul nicht installiert)")

  local modem, err = network.openModem()
  while not modem do
    logger.error(err .. " - neuer Versuch in 5 s")
    sleep(5)
    modem, err = network.openModem()
  end
  logger.info("Wired Modem erkannt: " .. modem)

  local upd = updater.new(cfg, { log = logger })
  local node = network.new(cfg, {
    getStatus = function() return { opState = "STANDBY", diagnostic = true, update = upd:summary() } end,
    onCommand = function(action, params)
      local handled, ok, info = upd:command(action, params)
      if handled then return ok, info end
      if action == "PING" then return true, "PONG" end
      return false, "UNSUPPORTED"
    end,
    onLink = function(event, info)
      if event == "connected" then logger.info("Datenuebertragung aktiv") end
    end,
    onChildEvent = function(event, id, child)
      logger.info(("%s: %s (%s, CC-ID %d)"):format(id, event, child.devType, child.computerId))
    end,
  })

  -- Die SCADA schickt im Diagnosemodus alle 20 s ein PING an jede Halle
  local function pinger()
    while true do
      sleep(20)
      for id, child in pairs(node.children) do
        if child.status == "ONLINE" then
          node:sendCommand(id, "PING", {}, function(ok, info)
            logger.info(("PING %s -> %s (%s)"):format(id, ok and "OK" or "FEHLER", tostring(info)))
          end)
        end
      end
    end
  end

  local tasks = { function() node:run() end, function() upd:loop() end }
  if cfg.deviceType == "SCADA" then tasks[#tasks + 1] = pinger end
  parallel.waitForAny(table.unpack(tasks))
end

function M.run(cfg)
  local ok, mod = pcall(require, MODULES[cfg.deviceType])
  if not ok then return diagnostic(cfg) end
  return mod.run(cfg)
end

return M
