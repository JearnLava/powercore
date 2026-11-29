-- powercore.ui: gemeinsame Bausteine fuer alle POWERCORE-Oberflaechen.
-- Funktioniert auf dem Computer-Terminal und auf Monitoren (term, monitor, window).
--
--   local s = ui.screen(monitor)       -- Bildschirm mit Zwischenpuffer
--   s:begin()                          -- leeren, Klickflaechen zuruecksetzen
--   s:text(x, y, "Text", fg, bg)
--   s:tile / s:bar / s:badge / s:button / s:table / s:tabs / s:title / s:sparkline
--   s:flush()                          -- fertig gezeichnetes Bild anzeigen
--   s:hit(x, y) -> id                  -- welche Klickflaeche liegt an dieser Stelle?
local M = {}

M.theme = {
  bg = colors.black, fg = colors.white, dim = colors.lightGray,
  panel = colors.gray, header = colors.blue, accent = colors.cyan,
  ok = colors.lime, warn = colors.yellow, bad = colors.red, orange = colors.orange,
  selected = colors.blue,
}

-- Einheitliche Farben fuer die Betriebs- und Netzwerkzustaende
M.STATUS = {
  RUNNING = colors.lime, ONLINE = colors.lime, STANDBY = colors.lightBlue,
  STARTING = colors.yellow, STOPPING = colors.yellow, FAULT = colors.red,
  ["COMM-LOST"] = colors.orange, MAINTENANCE = colors.purple,
  OFFLINE = colors.lightGray, UNKNOWN = colors.lightGray,
}

function M.statusColor(state) return M.STATUS[state] or M.STATUS.UNKNOWN end

function M.clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

function M.fmtKW(n) return ("%d kW"):format(math.floor((n or 0) + 0.5)) end

----------------------------------------------------------------------
-- Bildschirm
----------------------------------------------------------------------
local Screen = {}
Screen.__index = Screen

function M.screen(target)
  local w, h = target.getSize()
  local t = target
  -- Zwischenpuffer verhindert Flackern, besonders auf Monitoren
  if window and window.create then t = window.create(target, 1, 1, w, h, false) end
  return setmetatable({ target = target, t = t, w = w, h = h, hits = {} }, Screen)
end

function Screen:_color(fg, bg)
  self.t.setTextColor(fg or M.theme.fg)
  self.t.setBackgroundColor(bg or M.theme.bg)
end

function Screen:begin()
  self.hits = {}
  self:_color(M.theme.fg, M.theme.bg)
  self.t.clear()
end

function Screen:flush()
  if self.t.setVisible then
    self.t.setVisible(true)    -- zeigt den Puffer an
    self.t.setVisible(false)   -- weitere Zeichenbefehle gehen wieder in den Puffer
  end
end

--- Text mit Begrenzung auf den Bildschirmrand
function Screen:text(x, y, str, fg, bg)
  str = tostring(str)
  if y < 1 or y > self.h or x > self.w then return end
  if x < 1 then str = str:sub(2 - x); x = 1 end
  str = str:sub(1, self.w - x + 1)
  if #str == 0 then return end
  self:_color(fg, bg)
  self.t.setCursorPos(x, y)
  self.t.write(str)
end

function Screen:fill(x, y, w, h, bg)
  for row = y, y + h - 1 do self:text(x, row, string.rep(" ", math.max(0, w)), M.theme.fg, bg) end
end

--- Beschriftung rechtsbuendig an Position x (Ende des Textes bei x)
function Screen:textRight(x, y, str, fg, bg)
  str = tostring(str)
  self:text(x - #str + 1, y, str, fg, bg)
end

--- Titelleiste ueber die ganze Breite des Bereichs
function Screen:title(x, y, w, label, right)
  self:fill(x, y, w, 1, M.theme.header)
  self:text(x + 1, y, label, colors.white, M.theme.header)
  if right then self:textRight(x + w - 2, y, right, colors.white, M.theme.header) end
end

--- Kennzahl-Kachel: kleine Beschriftung, grosser Wert, Zusatzzeile
function Screen:tile(x, y, w, h, label, value, color, sub)
  self:fill(x, y, w, h, M.theme.panel)
  self:text(x + 1, y, label, M.theme.dim, M.theme.panel)
  self:text(x + 1, y + 1, value, color or M.theme.fg, M.theme.panel)
  if sub and h >= 3 then self:text(x + 1, y + 2, sub, M.theme.dim, M.theme.panel) end
end

--- Fortschrittsbalken (Anteil 0..1)
function Screen:bar(x, y, w, frac, color)
  frac = M.clamp(frac or 0, 0, 1)
  local filled = math.floor(w * frac + 0.5)
  self:fill(x, y, w, 1, M.theme.panel)
  if filled > 0 then self:fill(x, y, filled, 1, color or M.theme.ok) end
end

--- Farbige Statusanzeige, z. B. " RUNNING "
function Screen:badge(x, y, state, width)
  local label = " " .. state .. " "
  if width and #label < width then label = label .. string.rep(" ", width - #label) end
  self:text(x, y, label, colors.black, M.statusColor(state))
  return #label
end

--- Klickflaeche anlegen (spaeter mit s:hit abfragbar)
function Screen:region(id, x, y, w, h)
  self.hits[#self.hits + 1] = { id = id, x = x, y = y, w = w, h = h }
end

function Screen:hit(px, py)
  for i = #self.hits, 1, -1 do
    local r = self.hits[i]
    if px >= r.x and px < r.x + r.w and py >= r.y and py < r.y + r.h then return r.id end
  end
end

--- Schaltflaeche. opts: enabled (Standard true), color
function Screen:button(id, x, y, label, opts)
  opts = opts or {}
  local enabled = opts.enabled ~= false
  local text = " " .. label .. " "
  if enabled then
    self:text(x, y, text, colors.black, opts.color or M.theme.accent)
    self:region("btn:" .. id, x, y, #text, 1)
  else
    self:text(x, y, text, M.theme.dim, M.theme.panel)
  end
  return #text
end

--- Reiter. items: { {id=, label=, short=} }. Passt sich der Breite an.
function Screen:tabs(y, items, active)
  local function width(key)
    local n = 0
    for _, it in ipairs(items) do n = n + #(it[key] or it.label) + 2 end
    return n
  end
  local key = (width("label") + #items <= self.w) and "label" or "short"
  local x = 1
  self:fill(1, y, self.w, 1, M.theme.panel)
  for i, it in ipairs(items) do
    local text = " " .. (it[key] or it.label) .. " "
    local isActive = (i == active)
    self:text(x, y, text, isActive and colors.black or M.theme.fg, isActive and M.theme.accent or M.theme.panel)
    self:region("tab:" .. it.id, x, y, #text, 1)
    x = x + #text + 1
  end
end

--- Tabelle. cols: { {title=, width=Zahl (0 = Restbreite), align="right", get=function(row), color=function(row)} }
--- opts: selected (Zeilennummer), maxRows, rowId (Praefix fuer Klickflaechen)
--- Gibt die Anzahl angezeigter Zeilen zurueck.
function Screen:table(x, y, w, cols, rows, opts)
  opts = opts or {}
  local fixed, flex = 0, 0
  for _, c in ipairs(cols) do
    if c.width and c.width > 0 then fixed = fixed + c.width else flex = flex + 1 end
  end
  local gaps = #cols - 1
  local restW = math.max(3, w - fixed - gaps)
  local widths = {}
  for i, c in ipairs(cols) do
    widths[i] = (c.width and c.width > 0) and c.width or math.floor(restW / math.max(1, flex))
  end

  local function cell(cx, cy, c, wd, str, fg, bg)
    str = tostring(str)
    if #str > wd then str = str:sub(1, wd) end
    if c.align == "right" then str = string.rep(" ", wd - #str) .. str end
    self:text(cx, cy, str, fg, bg)
  end

  -- Kopfzeile
  self:fill(x, y, w, 1, M.theme.panel)
  local cx = x
  for i, c in ipairs(cols) do
    cell(cx, y, c, widths[i], c.title, M.theme.dim, M.theme.panel)
    cx = cx + widths[i] + 1
  end

  local maxRows = opts.maxRows or (self.h - y)
  local selected = opts.selected
  local offset = 0
  if selected and selected > maxRows then offset = selected - maxRows end
  local shown = 0
  for i = 1 + offset, math.min(#rows, maxRows + offset) do
    local row, ry = rows[i], y + 1 + shown
    local bg = (selected == i) and M.theme.selected or M.theme.bg
    self:fill(x, ry, w, 1, bg)
    cx = x
    for ci, c in ipairs(cols) do
      local fg = c.color and c.color(row) or M.theme.fg
      cell(cx, ry, c, widths[ci], c.get(row), fg, bg)
      cx = cx + widths[ci] + 1
    end
    if opts.rowId then self:region(opts.rowId .. i, x, ry, w, 1) end
    shown = shown + 1
  end
  return shown
end

--- Verlaufsdiagramm aus Saeulen. values: Liste, rechtsbuendig dargestellt.
function Screen:sparkline(x, y, w, h, values, maxValue, color)
  self:fill(x, y, w, h, M.theme.panel)
  maxValue = (maxValue and maxValue > 0) and maxValue or 1
  local n = #values
  for i = 1, w do
    local v = values[n - w + i]
    if v then
      local height = M.clamp(math.floor(v / maxValue * h + 0.5), (v > 0) and 1 or 0, h)
      if height > 0 then self:fill(x + i - 1, y + h - height, 1, height, color or M.theme.ok) end
    end
  end
end

return M
