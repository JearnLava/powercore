-- Zentrale SCADA (z. B. KWS-01): ueberwacht und steuert das gesamte Kraftwerk.
-- Sie kennt nur die Hallen direkt; Generatoren erscheinen ueber die Hallen-Statusmeldungen.
-- Befehle laufen SCADA -> Halle -> Generator und gelten erst als erfolgreich,
-- wenn der Generatorcomputer sie bestaetigt hat.
local logger  = require("core.logger")
local network = require("libraries.network")
local updater = require("libraries.updater")
local ui      = require("libraries.ui")

local M = {}
local Scada = {}
Scada.__index = Scada

M.PAGES = {
  { id = "dashboard",  label = "Dashboard",  short = "DASH" },
  { id = "generation", label = "Generation", short = "GEN"  },
  { id = "grid",       label = "Grid",       short = "GRID" },
  { id = "monitoring", label = "Monitoring", short = "MON"  },
  { id = "alarms",     label = "Alarms",     short = "ALRM" },
  { id = "network",    label = "Network",    short = "NET"  },
  { id = "system",     label = "System",     short = "SYS"  },
}

local EVENT_FILE = "/powercore/database/events.log"
local EVENT_FILE_MAX = 64 * 1024
local MAX_EVENTS = 200
local HISTORY_SIZE = 120
local SAMPLE_INTERVAL = 5
local CONFIRM_WINDOW = 5
local FEEDBACK_TIME = 15

local function now() return os.clock() end
local function clockString()
  if textutils and os.time then return textutils.formatTime(os.time(), true) end
  return "--:--"
end

function M.new(cfg)
  return setmetatable({
    cfg = cfg, node = nil, updater = nil, screen = nil,
    page = 1, sel = {}, events = {}, history = {}, lastSample = -math.huge,
    feedback = nil, confirm = nil,
  }, Scada)
end

function Scada:attach(node) self.node = node end

----------------------------------------------------------------------
-- Ereignisprotokoll
----------------------------------------------------------------------
function Scada:log(source, code, text)
  local ev = { time = clockString(), source = source, code = code, text = text or "" }
  table.insert(self.events, 1, ev)
  while #self.events > MAX_EVENTS do table.remove(self.events) end
  if fs and fs.open then
    pcall(function()
      if fs.exists(EVENT_FILE) and fs.getSize(EVENT_FILE) > EVENT_FILE_MAX then
        if fs.exists(EVENT_FILE .. ".old") then fs.delete(EVENT_FILE .. ".old") end
        fs.move(EVENT_FILE, EVENT_FILE .. ".old")
      end
      local f = fs.open(EVENT_FILE, "a")
      if f then f.writeLine(("%s %s %s %s"):format(ev.time, source, code, ev.text)); f.close() end
    end)
  end
end

function Scada:onChildEvent(event, id, child, data)
  if event == "alarm" then
    self:log((data and data.source) or id, (data and data.code) or "ALARM", data and data.text)
  elseif event == "comm-lost" then
    self:log(id, "COMM-LOST", "Kommunikation verloren")
  elseif event == "registered" then
    self:log(id, "INFO", "angemeldet")
  elseif event == "reconnected" then
    self:log(id, "INFO", "wieder erreichbar")
  end
end

----------------------------------------------------------------------
-- Datenmodell: fasst Hallen- und Generatordaten zusammen
----------------------------------------------------------------------
local function sortedKeys(t)
  local keys = {}
  for k in pairs(t or {}) do keys[#keys + 1] = k end
  table.sort(keys)
  return keys
end

function Scada:model()
  local m = {
    halls = {}, generators = {}, devices = {},
    totals = { power = 0, active = 0, generators = 0, halls = 0, hallsTotal = 0, alarms = 0, voltage = 0 },
  }
  local t = m.totals
  local children = self.node and self.node.children or {}
  local voltSum, voltN = 0, 0

  m.devices[1] = { id = self.cfg.deviceId, type = "SCADA", net = "ONLINE", isSelf = true,
                   update = self.updater and self.updater:summary() or nil }

  for _, hid in ipairs(sortedKeys(children)) do
    local ch = children[hid]
    local d = ch.data or {}
    local hallOnline = ch.status == "ONLINE"
    local hall = { id = hid, net = ch.status, cc = ch.computerId, lastSeen = ch.lastSeen,
                   power = 0, generators = 0, running = 0 }
    t.hallsTotal = t.hallsTotal + 1
    if hallOnline then t.halls = t.halls + 1 else t.alarms = t.alarms + 1 end
    m.devices[#m.devices + 1] = { id = hid, type = "HALL", net = ch.status, cc = ch.computerId,
                                  lastSeen = ch.lastSeen, update = d.update, parent = self.cfg.deviceId }

    local gens = d.generators or {}
    for _, gid in ipairs(sortedKeys(gens)) do
      local g = gens[gid]
      -- Faellt die Halle aus, sind auch ihre Generatordaten nicht mehr verlaesslich
      local net = hallOnline and g.net or "COMM-LOST"
      local op = hallOnline and g.opState or "COMM-LOST"
      local power = (net == "ONLINE") and (g.power or 0) or 0
      local gen = { id = gid, hall = hid, net = net, opState = op, rpm = g.rpm or 0,
                    voltage = g.voltage or 0, power = power, temperature = g.temperature or 0,
                    fault = g.fault, update = g.update }
      m.generators[#m.generators + 1] = gen
      m.devices[#m.devices + 1] = { id = gid, type = "GENERATOR", net = net, update = g.update, parent = hid }
      t.generators = t.generators + 1
      hall.generators = hall.generators + 1
      t.power = t.power + power
      hall.power = hall.power + power
      if op == "RUNNING" then
        t.active = t.active + 1
        hall.running = hall.running + 1
        voltSum, voltN = voltSum + gen.voltage, voltN + 1
      end
      -- Aktive Alarme: Stoerungen und verlorene Verbindungen (nur der Generator, nicht doppelt)
      if op == "FAULT" or (net ~= "ONLINE" and hallOnline) then t.alarms = t.alarms + 1 end
    end
    m.halls[#m.halls + 1] = hall
  end
  t.voltage = voltN > 0 and (voltSum / voltN) or 0
  return m
end

----------------------------------------------------------------------
-- Befehle
----------------------------------------------------------------------
function Scada:setFeedback(text, color)
  self.feedback = { text = text, color = color, at = now() }
end

function Scada:send(target, action, params, label)
  label = label or (target .. " " .. action)
  self:setFeedback(label .. ": gesendet ...", colors.yellow)
  self.node:sendCommand(target, action, params, function(ok, info)
    if ok then
      self:setFeedback(label .. ": bestaetigt" .. (info and (" (" .. tostring(info) .. ")") or ""), colors.lime)
      self:log(target, "CMD", action .. " bestaetigt")
    else
      self:setFeedback(label .. ": FEHLER " .. tostring(info), colors.red)
      self:log(target, "CMD-FEHLER", action .. " " .. tostring(info))
    end
  end)
end

--- Kritische Befehle (needConfirm) muessen innerhalb weniger Sekunden zweimal ausgeloest werden.
function Scada:request(target, action, params, label, needConfirm)
  if needConfirm then
    local key = target .. ":" .. action
    if not (self.confirm and self.confirm.key == key and now() <= self.confirm.expire) then
      self.confirm = { key = key, expire = now() + CONFIRM_WINDOW }
      self:setFeedback(label .. ": nochmal druecken zum Bestaetigen", colors.orange)
      return false
    end
    self.confirm = nil
  end
  self:send(target, action, params, label)
  return true
end

function Scada:selectedItem(m)
  local list = (M.PAGES[self.page].id == "generation") and m.generators or m.devices
  local idx = ui.clamp(self.sel[M.PAGES[self.page].id] or 1, 1, math.max(1, #list))
  return list[idx], idx, list
end

function Scada:button(name)
  local m = self:model()
  local item = self:selectedItem(m)
  if not item then return end
  local id = item.id

  if M.PAGES[self.page].id == "generation" then
    if name == "START" then self:request(id, "START", nil, id .. " START", false)
    elseif name == "STOP" then self:request(id, "STOP", nil, id .. " STOP", true)
    elseif name == "MAINT" then
      local act = (item.opState == "MAINTENANCE") and "MAINTENANCE_OFF" or "MAINTENANCE_ON"
      self:request(id, act, nil, id .. " " .. act, false)
    elseif name == "RESET" then self:request(id, "RESET", nil, id .. " RESET", false) end
    return
  end

  -- System-Seite
  local u = item.update
  if name == "UPDATE" then
    local label = id .. " UPDATE"
    if item.isSelf then
      if not self:request(id, "UPDATE", nil, label, true) then return end
      local ok, info = self.updater:install()
      self:setFeedback(label .. (ok and ": wird installiert" or (": FEHLER " .. tostring(info))), ok and colors.lime or colors.red)
    else
      self:request(id, "UPDATE", nil, label, true)
    end
  elseif name == "MODE" then
    local mode = (u and u.mode == "auto") and "manual" or "auto"
    if item.isSelf then
      self.updater:setMode(mode)
      self:setFeedback(id .. ": Update-Modus " .. mode, colors.lime)
    else
      self:request(id, "UPDATE_MODE", { mode = mode }, id .. " MODUS " .. mode, false)
    end
  elseif name == "CHECK" then
    if item.isSelf then
      local ok, err = self.updater:check()
      self:setFeedback(id .. (ok and ": Pruefung abgeschlossen" or (": FEHLER " .. tostring(err))), ok and colors.lime or colors.red)
    else
      self:request(id, "UPDATE_CHECK", nil, id .. " PRUEFEN", false)
    end
  end
end

----------------------------------------------------------------------
-- Eingabe
----------------------------------------------------------------------
function Scada:setPage(i) self.page = ui.clamp(i, 1, #M.PAGES) end

function Scada:activate(id)
  if not id then return end
  local pageId = id:match("^tab:(.+)$")
  if pageId then
    for i, p in ipairs(M.PAGES) do if p.id == pageId then self.page = i end end
    return
  end
  local row = id:match("^row:(%d+)$")
  if row then self.sel[M.PAGES[self.page].id] = tonumber(row) return end
  local btn = id:match("^btn:(.+)$")
  if btn then self:button(btn) end
end

function Scada:onClick(x, y)
  if self.screen then self:activate(self.screen:hit(x, y)) end
end

local NUMBER_KEYS = { one = 1, two = 2, three = 3, four = 4, five = 5, six = 6, seven = 7 }

function Scada:onKey(name)
  if NUMBER_KEYS[name] then return self:setPage(NUMBER_KEYS[name]) end
  local pageId = M.PAGES[self.page].id
  if name == "left" then return self:setPage(self.page - 1)
  elseif name == "right" then return self:setPage(self.page + 1)
  elseif name == "up" or name == "down" then
    local _, idx, list = self:selectedItem(self:model())
    self.sel[pageId] = ui.clamp(idx + (name == "down" and 1 or -1), 1, math.max(1, #list))
  elseif pageId == "generation" then
    local map = { s = "START", x = "STOP", m = "MAINT", r = "RESET" }
    if map[name] then self:button(map[name]) end
  elseif pageId == "system" then
    local map = { u = "UPDATE", m = "MODE", c = "CHECK" }
    if map[name] then self:button(map[name]) end
  end
end

----------------------------------------------------------------------
-- Zeichnen
----------------------------------------------------------------------
local function ageText(t)
  if not t then return "-" end
  return ("vor %d s"):format(math.max(0, math.floor(now() - t)))
end

local function updateText(u)
  if not u then return "-" end
  local s = u.installing and "wird installiert" or (u.available and ("-> " .. tostring(u.latest)) or "aktuell")
  return s .. "  " .. (u.mode == "auto" and "auto" or "manuell")
end

function Scada:tick()
  local t = now()
  if t - self.lastSample >= SAMPLE_INTERVAL then
    self.lastSample = t
    local power = self:model().totals.power
    self.history[#self.history + 1] = power
    while #self.history > HISTORY_SIZE do table.remove(self.history, 1) end
  end
end

local function statusCol(row) return ui.statusColor(row.opState or row.net) end

function Scada:drawDashboard(s, m, y)
  local t, w = m.totals, s.w
  local tw = math.floor((w - 3) / 4)
  local narrow = tw < 18
  local tiles = {
    { narrow and "Leistung" or "Gesamtleistung", ui.fmtKW(t.power), colors.white,
      narrow and "" or (t.active > 0 and "Einspeisung" or "keine Einspeisung") },
    { narrow and "Aktiv" or "Generatoren aktiv", ("%d / %d"):format(t.active, t.generators),
      t.active > 0 and colors.lime or colors.lightBlue },
    { narrow and "Hallen" or "Verbundene Hallen", ("%d / %d"):format(t.halls, t.hallsTotal),
      t.halls == t.hallsTotal and t.hallsTotal > 0 and colors.lime or colors.orange },
    { narrow and "Alarme" or "Aktive Alarme", tostring(t.alarms), t.alarms > 0 and colors.red or colors.lime },
  }
  for i, tile in ipairs(tiles) do
    s:tile(1 + (i - 1) * (tw + 1), y, tw, 3, tile[1], tile[2], tile[3], tile[4])
  end
  y = y + 4
  s:title(1, y, w, "Generatoruebersicht")
  s:table(2, y + 1, w - 2, {
    { title = "Generator", width = 10, get = function(g) return g.id end },
    { title = "Halle", width = 8, get = function(g) return g.hall end },
    { title = "Status", width = 12, get = function(g) return g.opState end, color = statusCol },
    { title = "Leistung", width = 0, align = "right", get = function(g) return ui.fmtKW(g.power) end },
  }, m.generators, { maxRows = s.h - 1 - (y + 1) })
  if #m.generators == 0 then s:text(2, y + 2, "Noch keine Generatoren verbunden", ui.theme.dim) end
end

function Scada:drawGeneration(s, m, y)
  local item, idx = self:selectedItem(m)
  s:title(1, y, s.w, "Generation", "Auswahl: Pfeile oder Klick")
  local rows = s.h - 1 - (y + 1) - 3
  s:table(2, y + 1, s.w - 2, {
    { title = "ID", width = 6, get = function(g) return g.id end },
    { title = "Status", width = 11, get = function(g) return g.opState end, color = statusCol },
    { title = "RPM", width = 5, align = "right", get = function(g) return g.rpm end },
    { title = "V", width = 4, align = "right", get = function(g) return g.voltage end },
    { title = "kW", width = 5, align = "right", get = function(g) return g.power end },
    { title = "Temp", width = 6, align = "right", get = function(g) return ("%.1f"):format(g.temperature) end },
    { title = "Fehler", width = 0, get = function(g) return g.fault or "" end, color = function() return colors.red end },
  }, m.generators, { selected = item and idx, maxRows = rows, rowId = "row:" })
  if #m.generators == 0 then s:text(2, y + 2, "Noch keine Generatoren verbunden", ui.theme.dim) return end

  local by = s.h - 2
  s:text(2, by - 1, "Auswahl: " .. item.id .. " (" .. item.opState .. ")", ui.theme.fg)
  local op = item.opState
  local x = 2
  x = x + s:button("START", x, by, "S START", { enabled = op == "STANDBY", color = colors.lime }) + 1
  x = x + s:button("STOP", x, by, "X STOP", { enabled = op == "RUNNING" or op == "STARTING", color = colors.red }) + 1
  x = x + s:button("MAINT", x, by, "M WARTUNG", { enabled = op == "STANDBY" or op == "MAINTENANCE", color = colors.purple }) + 1
  s:button("RESET", x, by, "R RESET", { enabled = op == "FAULT", color = colors.orange })
end

function Scada:drawGrid(s, m, y)
  local t = m.totals
  s:title(1, y, s.w, "Stromnetz")
  s:text(2, y + 1, ("Einspeisung gesamt:   %s"):format(ui.fmtKW(t.power)))
  s:text(2, y + 2, ("Aktive Generatoren:   %d / %d"):format(t.active, t.generators))
  s:text(2, y + 3, ("Mittlere Spannung:    %d V  (laufende Generatoren)"):format(math.floor(t.voltage + 0.5)))
  s:title(1, y + 5, s.w, "Hallen")
  s:table(2, y + 6, s.w - 2, {
    { title = "Halle", width = 10, get = function(h) return h.id end },
    { title = "Netz", width = 11, get = function(h) return h.net end, color = function(h) return ui.statusColor(h.net) end },
    { title = "Aktiv", width = 8, get = function(h) return h.running .. " / " .. h.generators end },
    { title = "Leistung", width = 0, align = "right", get = function(h) return ui.fmtKW(h.power) end },
  }, m.halls, { maxRows = s.h - 1 - (y + 6) - 1 })
  s:text(2, s.h - 1, "Schienen/Trafos/Schalter: keine Daten", ui.theme.dim)
end

function Scada:drawMonitoring(s, m, y)
  local chartH = math.max(3, math.min(8, math.floor((s.h - y) / 3)))
  local peak = 0
  for _, v in ipairs(self.history) do peak = math.max(peak, v) end
  s:title(1, y, s.w, "Gesamtleistung", ("Spitze %s"):format(ui.fmtKW(peak)))
  s:sparkline(1, y + 1, s.w, chartH, self.history, math.max(peak, 1), colors.lime)
  local gy = y + chartH + 2
  s:title(1, gy, s.w, "Generatoren", "Temperatur / Leistung")
  local barW = math.max(6, math.floor((s.w - 20) / 2))
  for i, g in ipairs(m.generators) do
    local ry = gy + i
    if ry >= s.h then break end
    s:text(1, ry, g.id, ui.statusColor(g.opState))
    s:bar(8, ry, barW, g.temperature / 100, g.temperature > 85 and colors.red or (g.temperature > 70 and colors.yellow or colors.lime))
    s:text(9 + barW, ry, ("%3d C"):format(math.floor(g.temperature)))
    s:bar(16 + barW, ry, barW, g.power / 250, colors.cyan)
  end
end

function Scada:drawAlarms(s, m, y)
  s:title(1, y, s.w, "Ereignisse", ("aktive Alarme: %d"):format(m.totals.alarms))
  s:table(2, y + 1, s.w - 2, {
    { title = "Zeit", width = 6, get = function(e) return e.time end },
    { title = "Quelle", width = 8, get = function(e) return e.source end },
    { title = "Code", width = 10, get = function(e) return e.code end,
      color = function(e) return (e.code == "INFO" or e.code == "CMD") and ui.theme.fg or colors.red end },
    { title = "Text", width = 0, get = function(e) return e.text end },
  }, self.events, { maxRows = s.h - 1 - (y + 1) })
  if #self.events == 0 then s:text(2, y + 2, "Keine Ereignisse", ui.theme.dim) end
end

function Scada:drawNetwork(s, m, y)
  s:title(1, y, s.w, "Netzwerk", ("%d Geraete"):format(#m.devices))
  s:table(2, y + 1, s.w - 2, {
    { title = "ID", width = 8, get = function(d) return d.id end },
    { title = "Typ", width = 10, get = function(d) return d.type end },
    { title = "Status", width = 11, get = function(d) return d.net end, color = function(d) return ui.statusColor(d.net) end },
    { title = "CC", width = 4, align = "right", get = function(d) return d.cc or "-" end },
    { title = "Zuletzt", width = 0, get = function(d) return d.lastSeen and ageText(d.lastSeen) or "" end },
  }, m.devices, { maxRows = s.h - 1 - (y + 1) })
end

function Scada:drawSystem(s, m, y)
  local item, idx = self:selectedItem(m)
  s:title(1, y, s.w, "System", "POWERCORE " .. tostring(self.cfg.version))
  s:table(2, y + 1, s.w - 2, {
    { title = "ID", width = 8, get = function(d) return d.id end },
    { title = "Typ", width = 10, get = function(d) return d.type end },
    { title = "Version", width = 8, get = function(d) return d.update and d.update.current or "-" end },
    { title = "Update", width = 0, get = function(d) return updateText(d.update) end,
      color = function(d) return (d.update and d.update.available) and colors.yellow or ui.theme.fg end },
  }, m.devices, { selected = idx, maxRows = s.h - 1 - (y + 1) - 2, rowId = "row:" })
  local by = s.h - 2
  local x = 2
  x = x + s:button("UPDATE", x, by, "U UPDATE", { enabled = item ~= nil and item.update ~= nil, color = colors.lime }) + 1
  x = x + s:button("MODE", x, by, "M MODUS", { enabled = item ~= nil and item.update ~= nil }) + 1
  s:button("CHECK", x, by, "C PRUEFEN", { enabled = item ~= nil and item.update ~= nil })
end

local DRAW = {
  dashboard = Scada.drawDashboard, generation = Scada.drawGeneration, grid = Scada.drawGrid,
  monitoring = Scada.drawMonitoring, alarms = Scada.drawAlarms, network = Scada.drawNetwork,
  system = Scada.drawSystem,
}

local HINTS = {
  dashboard = "1-7 Seite  Pfeile blaettern",
  generation = "Pfeile Auswahl  S Start  X Stop  M Wartung  R Reset",
  system = "Pfeile Auswahl  U Update  M Modus  C Pruefen",
}

function Scada:render(s)
  self.screen = s
  local m = self:model()
  s:begin()

  -- Kopfzeile
  s:fill(1, 1, s.w, 1, ui.theme.header)
  s:text(2, 1, "POWERCORE SCADA  " .. self.cfg.deviceId, colors.white, ui.theme.header)
  local state, color = "SYSTEM ONLINE", colors.lime
  if m.totals.hallsTotal == 0 then state, color = "KEINE HALLE", colors.orange
  elseif m.totals.alarms > 0 then state, color = ("ALARM (%d)"):format(m.totals.alarms), colors.red end
  s:textRight(s.w - 1, 1, state, color, ui.theme.header)

  s:tabs(2, M.PAGES, self.page)
  DRAW[M.PAGES[self.page].id](self, s, m, 4)

  -- Fusszeile: Rueckmeldung zum letzten Befehl oder Tastenhinweise
  local fb = self.feedback
  if fb and now() - fb.at < FEEDBACK_TIME then
    s:fill(1, s.h, s.w, 1, ui.theme.bg)
    s:text(1, s.h, fb.text, fb.color)
  else
    s:text(1, s.h, HINTS[M.PAGES[self.page].id] or "1-7 Seite  Pfeile blaettern", ui.theme.dim)
  end
  s:flush()
end

function Scada:options()
  return {
    onChildEvent = function(...) self:onChildEvent(...) end,
    onCommand = function(action, params)
      if self.updater then
        local handled, ok, info = self.updater:command(action, params)
        if handled then return ok, info end
      end
      if action == "PING" then return true, "PONG" end
      return false, "UNSUPPORTED"
    end,
  }
end

----------------------------------------------------------------------
-- Start
----------------------------------------------------------------------
local KEY_NAMES = {}

function M.run(cfg)
  local modem, err = network.openModem()
  while not modem do
    logger.error(err .. " - neuer Versuch in 5 s")
    sleep(5)
    modem, err = network.openModem()
  end
  logger.info("Wired Modem erkannt: " .. modem)

  local scada = M.new(cfg)
  scada.updater = updater.new(cfg, { log = logger })
  local node = network.new(cfg, scada:options())
  scada:attach(node)

  -- Monitor bevorzugen, sonst das Terminal des Computers
  local monitor = peripheral.find("monitor")
  local target = term.current()
  local monitorName
  if monitor then
    monitor.setTextScale(0.5)
    target = monitor
    monitorName = peripheral.getName(monitor)
    logger.info("Anzeige auf Monitor " .. monitorName)
  end
  local screen = ui.screen(target)

  local function uiLoop()
    local timer = os.startTimer(1)
    scada:tick(); scada:render(screen)
    while true do
      local ev, a, b, c = os.pullEvent()
      local ok, e = pcall(function()
        local redraw = false
        if ev == "timer" and a == timer then
          timer = os.startTimer(1); scada:tick(); redraw = true
        elseif ev == "mouse_click" and not monitorName then
          scada:onClick(b, c); redraw = true
        elseif ev == "monitor_touch" and a == monitorName then
          scada:onClick(b, c); redraw = true
        elseif ev == "key" then
          scada:onKey(keys.getName(a)); redraw = true
        elseif ev == "monitor_resize" or ev == "term_resize" then
          screen = ui.screen(target); redraw = true
        end
        if redraw then scada:render(screen) end
      end)
      if not ok then logger.error("SCADA-Oberflaeche: " .. tostring(e)) end
    end
  end

  parallel.waitForAny(function() node:run() end, uiLoop, function() scada.updater:loop() end)
end

return M
