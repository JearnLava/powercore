-- Hallencomputer (z. B. GWA-01): verwaltet alle Generatoren einer Halle.
-- Er sammelt Status und Alarme der Generatoren, fasst sie zusammen und
-- meldet alles an die zentrale SCADA weiter.
local logger  = require("core.logger")
local network = require("libraries.network")
local updater = require("libraries.updater")

local M = {}
local Hall = {}
Hall.__index = Hall

function M.new(cfg)
  return setmetatable({ cfg = cfg, node = nil, alarms = {}, updater = nil }, Hall)
end

function Hall:attach(node) self.node = node end

----------------------------------------------------------------------
-- Zusammenfassung der Generatoren
----------------------------------------------------------------------
--- Betriebsstatus eines Generators. Netzwerkstatus und Betriebsstatus bleiben
--- getrennt: bei COMM-LOST ist der letzte Betriebsstatus nicht mehr verlaesslich.
local function describe(child)
  local d = child.data or {}
  local online = child.status == "ONLINE"
  return {
    net = child.status,
    opState = online and (d.opState or "UNKNOWN") or "COMM-LOST",
    rpm = d.rpm or 0, voltage = d.voltage or 0,
    power = online and (d.power or 0) or 0,
    temperature = d.temperature or 0, fault = d.fault, source = d.source, update = d.update,
  }
end

function Hall:generators()
  local list = {}
  for id, child in pairs(self.node and self.node.children or {}) do
    if child.devType == "GENERATOR" then list[id] = describe(child) end
  end
  return list
end

function Hall:summary()
  local s = { total = 0, online = 0, running = 0, standby = 0, fault = 0, commLost = 0, power = 0 }
  for _, g in pairs(self:generators()) do
    s.total = s.total + 1
    if g.net == "ONLINE" then s.online = s.online + 1 else s.commLost = s.commLost + 1 end
    if g.opState == "RUNNING" then s.running = s.running + 1 end
    if g.opState == "STANDBY" then s.standby = s.standby + 1 end
    if g.opState == "FAULT" then s.fault = s.fault + 1 end
    s.power = s.power + g.power
  end
  return s
end

--- Statusdaten fuer die SCADA
function Hall:status()
  return { hall = self.cfg.hall, summary = self:summary(), generators = self:generators(),
           alarmCount = #self.alarms, update = self.updater and self.updater:summary() or nil }
end

----------------------------------------------------------------------
-- Ereignisse der Generatoren
----------------------------------------------------------------------
function Hall:_alarm(code, text, source)
  table.insert(self.alarms, 1, { code = code, text = text, source = source })
  while #self.alarms > 20 do table.remove(self.alarms) end
  if self.node then self.node:sendAlarm(code, text, source) end
end

function Hall:onChildEvent(event, id, child, data)
  if event == "registered" then
    logger.info("Generator registriert: " .. id)
  elseif event == "reconnected" then
    logger.info("Generator wieder erreichbar: " .. id)
  elseif event == "comm-lost" then
    self:_alarm("COMM-LOST", "Kommunikation verloren", id)
  elseif event == "alarm" then
    self:_alarm(data.code or "ALARM", data.text or "", id)   -- an die SCADA weiterreichen
  end
end

function Hall:options()
  return {
    getStatus = function() return self:status() end,
    onCommand = function(action, params)
      if self.updater then
        local handled, ok, info = self.updater:command(action, params)
        if handled then return ok, info end
      end
      if action == "PING" then return true, "PONG" end
      return false, "UNSUPPORTED"
    end,
    onChildEvent = function(...) self:onChildEvent(...) end,
    onLink = function(event) if event == "connected" then logger.info("Datenuebertragung aktiv") end end,
  }
end

----------------------------------------------------------------------
-- Lokale Anzeige
----------------------------------------------------------------------
local function draw(hall)
  if not term then return end
  local s, cfg = hall:summary(), hall.cfg
  term.clear(); term.setCursorPos(1, 1)
  print(("POWERCORE - HALL %s  %s  [SCADA: %s]"):format(cfg.hall, cfg.deviceId, hall.node.link.state))
  print(("Generatoren: %d  Online: %d  Running: %d  Standby: %d  Fault: %d"):format(
    s.total, s.online, s.running, s.standby, s.fault))
  print(("Leistung: %d kW"):format(s.power))
  print("")
  local ids = {}
  for id in pairs(hall:generators()) do ids[#ids + 1] = id end
  table.sort(ids)
  local gens = hall:generators()
  for _, id in ipairs(ids) do
    local g = gens[id]
    print(("%-6s %-10s %4d kW %5.1f C"):format(id, g.opState, g.power, g.temperature))
  end
  local u = hall.updater and hall.updater:summary()
  if u and (u.installing or u.available) then
    print("")
    print(u.installing and "Update wird installiert ..."
      or ("Update %s verfuegbar (%s): 'update'"):format(tostring(u.latest), u.mode))
  end
  if #hall.alarms > 0 then
    print("")
    for i = 1, math.min(3, #hall.alarms) do
      local a = hall.alarms[i]
      print(("! %s %s %s"):format(a.source, a.code, a.text))
    end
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

  local hall = M.new(cfg)
  hall.updater = updater.new(cfg, { log = logger })   -- Halle darf jederzeit neu starten
  local node = network.new(cfg, hall:options())
  hall:attach(node)

  local function loop()
    while true do
      sleep(1)
      local ok, e = pcall(draw, hall)
      if not ok then logger.error("Anzeige: " .. tostring(e)) end
    end
  end
  parallel.waitForAny(function() node:run() end, loop, function() hall.updater:loop() end)
end

return M
