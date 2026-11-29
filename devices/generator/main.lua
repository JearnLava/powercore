-- Generatorcomputer (z. B. GA-01): verwaltet genau einen Generator.
-- Der Controller ist vom Netzwerk getrennt, damit Schutzfunktionen auch
-- ohne Verbindung zur Halle weiterlaufen.
local logger  = require("core.logger")
local network = require("libraries.network")
local updater = require("libraries.updater")

local M = {}

M.LIMITS = { maxTemperature = 95, maxRpm = 1800, resetTemperature = 80 }
M.START_TIME = 5   -- Sekunden bis RUNNING
M.STOP_TIME  = 5   -- Sekunden bis STANDBY

----------------------------------------------------------------------
-- Controller: Betriebszustand, Befehle, Schutz
----------------------------------------------------------------------
local Controller = {}
Controller.__index = Controller

function M.new(cfg, driver)
  driver = driver or require("devices.generator.drivers.simulated").new()
  return setmetatable({
    cfg = cfg, driver = driver, state = "STANDBY", timer = 0,
    lastValues = driver:read(), fault = nil,
    onAlarm = function() end,   -- wird von run() auf node:sendAlarm gesetzt
  }, Controller)
end

function Controller:_set(state)
  if state ~= self.state then
    logger.info(("Betriebszustand: %s -> %s"):format(self.state, state))
    self.state = state
    self.timer = 0
  end
end

--- Verarbeitet einen Befehl. Gibt ok, info zurueck (bei ok=false: Grund).
function Controller:command(action, params)
  local s = self.state
  if action == "START" then
    if s == "RUNNING" or s == "STARTING" then return false, "ALREADY_RUNNING" end
    if s ~= "STANDBY" then return false, "NOT_ALLOWED_IN_" .. s end
    self.driver:setRunning(true)
    self:_set("STARTING")
    return true, "STARTING"
  elseif action == "STOP" then
    if s ~= "RUNNING" and s ~= "STARTING" then return false, "NOT_RUNNING" end
    self.driver:setRunning(false)
    self:_set("STOPPING")
    return true, "STOPPING"
  elseif action == "MAINTENANCE_ON" then
    if s ~= "STANDBY" then return false, "NOT_ALLOWED_IN_" .. s end
    self:_set("MAINTENANCE")
    return true, "MAINTENANCE"
  elseif action == "MAINTENANCE_OFF" then
    if s ~= "MAINTENANCE" then return false, "NOT_IN_MAINTENANCE" end
    self:_set("STANDBY")
    return true, "STANDBY"
  elseif action == "RESET" then
    if s ~= "FAULT" then return false, "NO_FAULT" end
    if self.lastValues.temperature > M.LIMITS.resetTemperature then
      return false, "TOO_HOT"
    end
    self.fault = nil
    self:_set("STANDBY")
    return true, "STANDBY"
  elseif action == "PING" then
    return true, "PONG"
  elseif action == "SIM" then   -- nur fuer den simulierten Treiber
    if not self.driver.inject then return false, "UNSUPPORTED" end
    return self.driver:inject(params and params.fault or ""), "SIM"
  end
  return false, "UNSUPPORTED"
end

function Controller:_trip(code, text)
  self.driver:setRunning(false)
  self.fault = { code = code, text = text }
  self:_set("FAULT")
  logger.error("STOERUNG " .. code .. ": " .. text)
  self.onAlarm(code, text)
end

--- Ein Schritt (dt Sekunden): Messwerte lesen, Schutz pruefen, Zustaende wechseln.
function Controller:step(dt)
  if self.driver.tick then self.driver:tick(dt) end
  local v = self.driver:read()
  self.lastValues = v

  -- Schutzfunktionen: unabhaengig vom Netzwerk
  local s = self.state
  if s == "STARTING" or s == "RUNNING" or s == "STOPPING" then
    if v.temperature > M.LIMITS.maxTemperature then
      return self:_trip("OVERTEMP", ("Temperatur %.1f C"):format(v.temperature))
    elseif v.rpm > M.LIMITS.maxRpm then
      return self:_trip("OVERSPEED", ("Drehzahl %d RPM"):format(v.rpm))
    end
  end

  self.timer = self.timer + dt
  if s == "STARTING" and self.timer >= M.START_TIME then self:_set("RUNNING")
  elseif s == "STOPPING" and self.timer >= M.STOP_TIME then self:_set("STANDBY") end
end

--- Statusdaten fuer PCRP (Betriebsstatus, nicht Netzwerkstatus!)
function Controller:status()
  local v = self.lastValues
  return {
    opState = self.state, rpm = v.rpm, voltage = v.voltage, power = v.power,
    temperature = v.temperature, source = self.driver.name,
    fault = self.fault and self.fault.code or nil,
  }
end

----------------------------------------------------------------------
-- Lokale Anzeige (einfach, bis die UI-Engine steht)
----------------------------------------------------------------------
local function draw(ctrl, node, upd)
  if not term then return end
  local st = ctrl:status()
  term.clear(); term.setCursorPos(1, 1)
  print("POWERCORE  " .. ctrl.cfg.deviceId .. "  [" .. st.source .. "]")
  print(("Halle:    %s (%s)"):format(ctrl.cfg.parent, node.link.state))
  print("Zustand:  " .. st.opState .. (st.fault and (" / " .. st.fault) or ""))
  print(("Drehzahl: %d RPM"):format(st.rpm))
  print(("Spannung: %d V"):format(st.voltage))
  print(("Leistung: %d kW"):format(st.power))
  print(("Temp.:    %.1f C"):format(st.temperature))
  local u = upd:summary()
  if u.installing then
    print("Update wird installiert ...")
  elseif u.available then
    print(("Update %s verfuegbar (%s): 'update'"):format(tostring(u.latest), u.mode))
  end
end

----------------------------------------------------------------------
-- Start
----------------------------------------------------------------------
function M.run(cfg)
  local modem, err = network.openModem()
  while not modem do
    logger.error(err .. " - neuer Versuch in 5 s")
    sleep(5)
    modem, err = network.openModem()
  end
  logger.info("Wired Modem erkannt: " .. modem)

  local ctrl = M.new(cfg)
  -- Neustart fuers Update nur, wenn der Generator nicht in Betrieb ist
  local upd = updater.new(cfg, {
    log = logger,
    canRestart = function()
      local s = ctrl.state
      return s ~= "STARTING" and s ~= "RUNNING" and s ~= "STOPPING"
    end,
  })
  local node = network.new(cfg, {
    getStatus = function()
      local st = ctrl:status()
      st.update = upd:summary()
      return st
    end,
    onCommand = function(action, params)
      local handled, ok, info = upd:command(action, params)
      if handled then return ok, info end
      return ctrl:command(action, params)
    end,
    onLink = function(event) if event == "connected" then logger.info("Datenuebertragung aktiv") end end,
  })
  ctrl.onAlarm = function(code, text) node:sendAlarm(code, text) end

  local function loop()
    local last = os.clock()
    while true do
      sleep(1)
      local now = os.clock()
      local ok, e = pcall(ctrl.step, ctrl, now - last)
      if not ok then logger.error("Steuerfehler: " .. tostring(e)) end
      last = now
      draw(ctrl, node, upd)
    end
  end

  parallel.waitForAny(function() node:run() end, loop, function() upd:loop() end)
end

return M
