-- Simulierter Generator-Treiber.
-- Jeder Treiber liefert dieselbe Schnittstelle:
--   driver.name                    Anzeigename der Datenquelle
--   driver:setRunning(bool)        Generator starten/stoppen
--   driver:tick(dt)                Zeit voranschreiten lassen (nur Simulation)
--   driver:read() -> { rpm, voltage, power, temperature }
--   driver:inject(name)            Stoerung ausloesen (nur Simulation)
-- Ein echter Treiber (devices/generator/drivers/peripheral.lua) kommt,
-- sobald Create: Power Grid bzw. die Addon-Mod ein Peripheral anbietet.
local M = {}
M.__index = M

local NOMINAL = { rpm = 1500, voltage = 400, power = 250, temperature = 72 }  -- kW fuer power
local AMBIENT = 20

function M.new()
  return setmetatable({ name = "SIMULATION", running = false, rpm = 0, temp = AMBIENT }, M)
end

function M:setRunning(on) self.running = on and true or false end

function M:tick(dt)
  local targetRpm = self.running and NOMINAL.rpm or 0
  self.rpm = self.rpm + (targetRpm - self.rpm) * math.min(1, 0.3 * dt)
  if self.rpm < 1 then self.rpm = 0 end
  local targetTemp = AMBIENT + (NOMINAL.temperature - AMBIENT) * (self.rpm / NOMINAL.rpm)
  if self.overheat then targetTemp = targetTemp + 40 end
  self.temp = self.temp + (targetTemp - self.temp) * math.min(1, 0.1 * dt)
end

function M:read()
  local f = self.rpm / NOMINAL.rpm
  return {
    rpm = math.floor(self.rpm + 0.5),
    voltage = math.floor(NOMINAL.voltage * f + 0.5),
    power = math.floor(NOMINAL.power * f + 0.5),
    temperature = math.floor(self.temp * 10 + 0.5) / 10,
  }
end

function M:inject(name)
  if name == "overheat" then self.overheat = true; self.temp = math.max(self.temp, 90)
  elseif name == "clear" then self.overheat = false
  else return false end
  return true
end

return M
