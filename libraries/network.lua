-- powercore.network: Verbindungsverwaltung auf Basis von PCRP und rednet.
--
-- Ein Node kann gleichzeitig
--   * nach oben verbunden sein (Generator -> Halle, Halle -> SCADA) und
--   * Kinder verwalten (Halle: Generatoren, SCADA: Hallen).
--
-- Benutzung:
--   local network = require("libraries.network")
--   network.openModem()
--   local node = network.new(cfg, {
--     getStatus    = function() return { ... } end,          -- Geraet mit Parent
--     onCommand    = function(action, params) return ok, info end,
--     onLink       = function(event, info) end,              -- "connected" | "lost" | "rejected"
--     onChildEvent = function(event, childId, child, data) end,
--   })
--   node:run()   -- blockiert, am besten mit parallel.waitForAny
local pcrp = require("protocol.pcrp")

local M = {}
local Node = {}
Node.__index = Node

----------------------------------------------------------------------
-- Modem
----------------------------------------------------------------------
--- Oeffnet ein Wired Modem fuer rednet. Gibt Name oder nil, fehler zurueck.
function M.openModem()
  local modem = peripheral.find("modem", function(_, m) return not m.isWireless() end)
  if not modem then return nil, "Kein Wired Modem gefunden" end
  local name = peripheral.getName(modem)
  if not rednet.isOpen(name) then rednet.open(name) end
  return name
end

----------------------------------------------------------------------
-- Node
----------------------------------------------------------------------
function M.new(cfg, opts)
  opts = opts or {}
  local self = setmetatable({}, Node)
  self.cfg = cfg
  self.id = cfg.deviceId
  self.devType = cfg.deviceType
  self.opts = opts
  self.seq = 0
  self.hasChildren = pcrp.ACCEPTS[cfg.deviceType] ~= nil
  self.hasParent = cfg.parent ~= nil
  self.children = {}   -- [id] = { computerId, devType, name, status, lastSeen, data, alarms }
  self.pending = {}    -- eigene Befehle: [cmdId] = { cb, expire }
  self.routes = {}     -- weitergeleitete Befehle: [cmdId] = { from, expire }
  self.alarmQueue = {} -- Alarme, die noch nicht zugestellt werden konnten
  self.link = {
    state = "SEARCHING", computerId = nil, lastAck = 0,
    lastHello = -math.huge, lastHeartbeat = -math.huge, lastStatus = -math.huge,
    error = nil,
  }
  self.log = opts.logger or require("core.logger")
  return self
end

local function now() return os.clock() end

function Node:_send(computerId, msgType, data, to)
  self.seq = self.seq + 1
  local msg = pcrp.new(self.id, self.devType, msgType, self.seq, to, data)
  if computerId then
    rednet.send(computerId, msg, pcrp.PROTOCOL)
  else
    rednet.broadcast(msg, pcrp.PROTOCOL)
  end
  return msg
end

function Node:_ack(computerId, ackType, ok, extra)
  local data = extra or {}
  data.ok = ok
  data.ackType = ackType
  self:_send(computerId, "ACK", data)
end

function Node:_emitChild(event, childId, data)
  if self.opts.onChildEvent then
    self.opts.onChildEvent(event, childId, self.children[childId], data)
  end
end

function Node:_emitLink(event, info)
  if self.opts.onLink then self.opts.onLink(event, info) end
end

----------------------------------------------------------------------
-- Nachrichten von Kindern (wir sind Halle oder SCADA)
----------------------------------------------------------------------
function Node:_touch(child)
  child.lastSeen = now()
  if child.status ~= "ONLINE" then
    child.status = "ONLINE"
    self:_emitChild("reconnected", child.id)
  end
end

function Node:_knownChild(sender, msg, ackType)
  local child = self.children[msg.id]
  if child and child.computerId == sender then
    self:_touch(child)
    return child
  end
  -- Unbekannt (z. B. nach Neustart der Zentrale): Kind muss sich neu melden
  self:_ack(sender, ackType, false, { reason = "UNKNOWN" })
  return nil
end

function Node:_onHello(sender, msg)
  if not self.hasChildren or msg.to ~= self.id then return end
  if not pcrp.ACCEPTS[self.devType][msg.devType] then
    return self:_ack(sender, "HELLO", false, { reason = "WRONG_TYPE", ackSeq = msg.seq })
  end
  local existing = self.children[msg.id]
  if existing and existing.computerId ~= sender and existing.status == "ONLINE" then
    self.log.error(("Doppelte Kennung %s (CC-ID %d und %d)"):format(msg.id, existing.computerId, sender))
    return self:_ack(sender, "HELLO", false, { reason = "DUPLICATE_ID", ackSeq = msg.seq })
  end
  local isNew = existing == nil
  local child = existing or { id = msg.id, alarms = {} }
  child.computerId = sender
  child.devType = msg.devType
  child.name = msg.data.name or msg.id
  child.status = "ONLINE"
  child.lastSeen = now()
  self.children[msg.id] = child
  self:_ack(sender, "HELLO", true, { ackSeq = msg.seq })
  self:_emitChild(isNew and "registered" or "reconnected", msg.id)
end

function Node:_onHeartbeat(sender, msg)
  if not self.hasChildren then return end
  if self:_knownChild(sender, msg, "HEARTBEAT") then
    self:_ack(sender, "HEARTBEAT", true, { ackSeq = msg.seq })
  end
end

function Node:_onStatus(sender, msg)
  if not self.hasChildren then return end
  local child = self:_knownChild(sender, msg, "STATUS")
  if not child then return end
  child.data = msg.data
  self:_ack(sender, "STATUS", true, { ackSeq = msg.seq })
  self:_emitChild("status", msg.id, msg.data)
end

function Node:_onAlarm(sender, msg)
  if not self.hasChildren then return end
  local child = self:_knownChild(sender, msg, "ALARM")
  if not child then return end
  table.insert(child.alarms, 1, msg.data)
  while #child.alarms > 20 do table.remove(child.alarms) end
  self:_ack(sender, "ALARM", true, { ackSeq = msg.seq })
  self:_emitChild("alarm", msg.id, msg.data)
end

----------------------------------------------------------------------
-- Befehle (laufen von oben nach unten, Bestaetigung von unten nach oben)
----------------------------------------------------------------------
function Node:_onCommand(sender, msg)
  local d = msg.data
  if sender ~= self.link.computerId then
    return self:_ack(sender, "COMMAND", false, { cmdId = d.cmdId, reason = "NOT_PARENT" })
  end
  if d.target == self.id then
    if not self.opts.onCommand then
      return self:_ack(sender, "COMMAND", false, { cmdId = d.cmdId, reason = "NO_HANDLER" })
    end
    local okCall, ok, info = pcall(self.opts.onCommand, d.action, d.params or {})
    if not okCall then ok, info = false, tostring(ok) end
    return self:_ack(sender, "COMMAND", ok and true or false,
      { cmdId = d.cmdId, reason = (not ok) and info or nil, info = ok and info or nil })
  end
  local child = self.hasChildren and self.children[d.target]
  if not child then
    return self:_ack(sender, "COMMAND", false, { cmdId = d.cmdId, reason = "UNKNOWN_TARGET" })
  end
  if child.status ~= "ONLINE" then
    return self:_ack(sender, "COMMAND", false, { cmdId = d.cmdId, reason = "TARGET_UNREACHABLE" })
  end
  self.routes[d.cmdId] = { from = sender, expire = now() + pcrp.FORWARD_TIMEOUT }
  self:_send(child.computerId, "COMMAND", d, d.target)
end

--- Sendet einen Befehl. callback(ok, infoOderGrund) wird genau einmal aufgerufen
--- und zwar erst, wenn die Bestaetigung des Zielgeraets da ist (oder Timeout/Fehler).
--- `via` (optional): Kennung des direkten Kindes, ueber das geroutet wird.
function Node:sendCommand(targetId, action, params, callback, via)
  callback = callback or function() end
  local hop = via
  if not hop then
    if self.children[targetId] then
      hop = targetId
    else
      local letter = targetId:match("^G(%u)%-")
      if letter then
        for id in pairs(self.children) do
          if id:match("^GW" .. letter .. "%-") then hop = id break end
        end
      end
    end
  end
  local child = hop and self.children[hop]
  if not child then return callback(false, "NO_ROUTE") end
  if child.status ~= "ONLINE" then return callback(false, "TARGET_UNREACHABLE") end

  self.seq = self.seq + 1
  local cmdId = self.id .. "-" .. self.seq
  self.pending[cmdId] = { cb = callback, expire = now() + pcrp.COMMAND_TIMEOUT }
  self:_send(child.computerId, "COMMAND", {
    cmdId = cmdId, target = targetId, action = action, params = params or {},
  }, hop)
  return cmdId
end

----------------------------------------------------------------------
-- ACK-Verarbeitung
----------------------------------------------------------------------
function Node:_onAck(sender, msg)
  local d = msg.data

  -- Befehlsbestaetigung?
  if d.cmdId then
    local route = self.routes[d.cmdId]
    if route then
      self.routes[d.cmdId] = nil
      return self:_send(route.from, "ACK", d)   -- unveraendert nach oben
    end
    local p = self.pending[d.cmdId]
    if p then
      self.pending[d.cmdId] = nil
      p.cb(d.ok and true or false, d.ok and d.info or d.reason)
    end
    return
  end

  -- Verbindung zum Parent
  if not self.hasParent or msg.id ~= self.cfg.parent then return end
  local link = self.link
  if d.ackType == "HELLO" then
    if d.ok then
      link.state, link.computerId, link.lastAck, link.error = "CONNECTED", sender, now(), nil
      link.lastHeartbeat, link.lastStatus = now(), -math.huge
      self.log.info("Verbindung bestaetigt: " .. msg.id)
      self:_emitLink("connected", { parent = msg.id, computerId = sender })
      self:_flushAlarms()
    else
      link.error = d.reason
      self.log.error("Anmeldung abgelehnt: " .. tostring(d.reason))
      self:_emitLink("rejected", { reason = d.reason })
    end
  elseif sender == link.computerId then
    if d.ok then
      link.lastAck = now()
    elseif d.reason == "UNKNOWN" then
      self:_loseLink("Parent kennt uns nicht mehr")
    end
  end
end

function Node:_loseLink(reason)
  if self.link.state == "CONNECTED" then
    self.log.warn("COMM-LOST zu " .. self.cfg.parent .. ": " .. reason)
    self:_emitLink("lost", { reason = reason })
  end
  self.link.state = "SEARCHING"
  self.link.computerId = nil
  self.link.lastHello = -math.huge
end

----------------------------------------------------------------------
-- Alarme nach oben
----------------------------------------------------------------------
function Node:_flushAlarms()
  while #self.alarmQueue > 0 and self.link.state == "CONNECTED" do
    self:_send(self.link.computerId, "ALARM", table.remove(self.alarmQueue, 1), self.cfg.parent)
  end
end

--- Meldet einen Alarm. Ist keine Verbindung da, wird er zwischengespeichert (max. 20).
--- `source` (optional): Kennung des urspruenglichen Melders, z. B. bei weitergeleiteten Alarmen.
function Node:sendAlarm(code, text, source)
  table.insert(self.alarmQueue, {
    code = code, text = text, source = source or self.id,
    time = os.epoch and os.epoch("utc") or 0,
  })
  while #self.alarmQueue > 20 do table.remove(self.alarmQueue, 1) end
  self:_flushAlarms()
end

----------------------------------------------------------------------
-- Zeitgesteuerte Aufgaben (1x pro Sekunde)
----------------------------------------------------------------------
function Node:_tick()
  local t = now()
  local link = self.link

  if self.hasParent then
    if link.state == "CONNECTED" then
      if t - link.lastAck > pcrp.LINK_TIMEOUT then
        self:_loseLink("keine Antwort")
      else
        if t - link.lastHeartbeat >= pcrp.HEARTBEAT_INTERVAL then
          link.lastHeartbeat = t
          self:_send(link.computerId, "HEARTBEAT", {}, self.cfg.parent)
        end
        if self.opts.getStatus and t - link.lastStatus >= pcrp.STATUS_INTERVAL then
          link.lastStatus = t
          local ok, status = pcall(self.opts.getStatus)
          if ok and type(status) == "table" then
            self:_send(link.computerId, "STATUS", status, self.cfg.parent)
          end
        end
      end
    end
    if link.state == "SEARCHING" and t - link.lastHello >= pcrp.HELLO_INTERVAL then
      link.lastHello = t
      self.log.info("Suche " .. self.cfg.parent .. " ...")
      self:_send(nil, "HELLO", { name = self.cfg.name }, self.cfg.parent)
    end
  end

  for id, child in pairs(self.children) do
    if child.status == "ONLINE" and t - child.lastSeen > pcrp.LINK_TIMEOUT then
      child.status = "COMM-LOST"
      self.log.warn("COMM-LOST: " .. id)
      self:_emitChild("comm-lost", id)
    end
  end

  for cmdId, p in pairs(self.pending) do
    if t > p.expire then
      self.pending[cmdId] = nil
      p.cb(false, "TIMEOUT")
    end
  end
  for cmdId, r in pairs(self.routes) do
    if t > r.expire then
      self.routes[cmdId] = nil
      self:_ack(r.from, "COMMAND", false, { cmdId = cmdId, reason = "TIMEOUT" })
    end
  end
end

----------------------------------------------------------------------
-- Hauptschleife
----------------------------------------------------------------------
local HANDLERS = {
  HELLO = Node._onHello, HEARTBEAT = Node._onHeartbeat, STATUS = Node._onStatus,
  ALARM = Node._onAlarm, COMMAND = Node._onCommand, ACK = Node._onAck,
}

function Node:_dispatch(sender, msg)
  local ok, err = pcrp.validate(msg)
  if not ok then return self.log.warn("Ungueltige PCRP-Nachricht: " .. err) end
  if msg.id == self.id and sender ~= os.getComputerID() then
    -- Gleiche Kennung auf einem anderen Computer
    self.log.error(("Kennung %s wird auch von CC-ID %d benutzt!"):format(self.id, sender))
    return
  end
  HANDLERS[msg.type](self, sender, msg)
end

function Node:run()
  local timer = os.startTimer(0)
  while true do
    local event, a, b, c = os.pullEvent()
    if event == "rednet_message" and c == pcrp.PROTOCOL then
      local ok, err = pcall(self._dispatch, self, a, b)
      if not ok then self.log.error("PCRP-Fehler: " .. tostring(err)) end
    elseif event == "timer" and a == timer then
      local ok, err = pcall(self._tick, self)
      if not ok then self.log.error("Tick-Fehler: " .. tostring(err)) end
      timer = os.startTimer(1)
    end
  end
end

return M
