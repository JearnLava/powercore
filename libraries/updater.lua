-- powercore.updater: Updates erkennen, pruefen und installieren.
--
-- Funktionen (fuer das Kommando 'update'):
--   M.loadCfg(), M.saveCfg(cfg)
--   M.quickCheck(cfg)        nur das Manifest laden, Version vergleichen
--   M.prepare(cfg, channel)  alle Dateien laden und pruefen (aendert nichts)
--   M.apply(cfg, plan)       Dateien schreiben, Konfiguration beibehalten
--
-- Dienst fuer den Dauerbetrieb:
--   local upd = M.new(cfg, { canRestart = function() return true end, log = logger })
--   parallel: upd:loop()
--   upd:summary(), upd:install(), upd:setMode("auto" | "manual")
--
-- Eine neue Version wird erkannt, wenn sich `version` in manifest.lua aendert.
local M = {}

M.ROOT = "/powercore"
M.DEFAULT_REPO = "JearnLava/powercore"
M.DEFAULT_CHANNEL = "main"
M.DEFAULT_INTERVAL = 600     -- Sekunden zwischen Pruefungen
M.RETRY_BUSY = 30            -- Sekunden, bis eine aufgeschobene Installation neu versucht wird
M.REBOOT_DELAY = 3

----------------------------------------------------------------------
-- Dateien
----------------------------------------------------------------------
local function readFile(path)
  if not fs.exists(path) or fs.isDir(path) then return nil end
  local f = fs.open(path, "r")
  local data = f.readAll(); f.close()
  return data
end

local function writeFile(path, data)
  local f = fs.open(path, "w")
  f.write(data); f.close()
end

function M.loadCfg()
  local text = readFile(M.ROOT .. "/config/device.cfg")
  local cfg = text and textutils.unserialize(text)
  if type(cfg) == "table" and cfg.deviceType then return cfg end
  return nil
end

function M.saveCfg(cfg)
  writeFile(M.ROOT .. "/config/device.cfg", textutils.serialize(cfg))
end

----------------------------------------------------------------------
-- Download
----------------------------------------------------------------------
local function download(cfg, channel, path)
  if not http then return nil, "HTTP-API ist deaktiviert" end
  local repo = cfg.repo or M.DEFAULT_REPO
  local stamp = tostring(os.epoch and os.epoch("utc") or os.clock())
  -- Der Zeitstempel umgeht den Zwischenspeicher von GitHub
  local url = ("https://raw.githubusercontent.com/%s/%s/%s?t=%s"):format(repo, channel, path, stamp)
  local r, err = http.get(url)
  if not r then return nil, err end
  local data = r.readAll(); r.close()
  return data
end

function M.fetchManifest(cfg, channel)
  local text, err = download(cfg, channel or cfg.channel or M.DEFAULT_CHANNEL, "manifest.lua")
  if not text then return nil, "manifest.lua nicht ladbar: " .. tostring(err) end
  local fn = load(text, "=manifest", "t", {})
  local ok, manifest = pcall(fn or function() error("defekt") end)
  if not ok or type(manifest) ~= "table" then return nil, "manifest.lua ist fehlerhaft" end
  return manifest
end

--- Leichte Pruefung: nur das Manifest. Gibt true, {available, current, latest} zurueck.
function M.quickCheck(cfg)
  local manifest, err = M.fetchManifest(cfg)
  if not manifest then return false, err end
  return true, {
    available = manifest.version ~= nil and manifest.version ~= cfg.version,
    current = cfg.version, latest = manifest.version,
  }
end

--- Laedt alle Dateien dieses Geraets und prueft sie. Aendert nichts auf dem Computer.
--- Gibt plan oder nil, fehler zurueck.
function M.prepare(cfg, channel)
  channel = channel or cfg.channel or M.DEFAULT_CHANNEL
  local manifest, err = M.fetchManifest(cfg, channel)
  if not manifest then return nil, err end

  local files = {}
  for _, f in ipairs(manifest.common) do files[#files + 1] = f end
  for _, f in ipairs(manifest.profiles[cfg.deviceType] or {}) do files[#files + 1] = f end

  local changes = {}
  for _, path in ipairs(files) do
    local data, derr = download(cfg, channel, path)
    if not data then return nil, ("%s nicht ladbar: %s"):format(path, tostring(derr)) end
    if #data == 0 then return nil, path .. " ist leer" end
    if path:match("%.lua$") then
      local chunk, serr = load(data, "=" .. path)
      if not chunk then return nil, ("%s hat einen Syntaxfehler: %s"):format(path, tostring(serr)) end
    end
    if readFile(fs.combine(M.ROOT, path)) ~= data then
      changes[#changes + 1] = { path = path, data = data }
    end
  end
  return { manifest = manifest, channel = channel, changes = changes,
           versionChanged = cfg.version ~= manifest.version or cfg.channel ~= channel }
end

--- Schreibt die Dateien des Plans. Alte Dateien kommen nach /powercore/backup.
function M.apply(cfg, plan)
  for _, c in ipairs(plan.changes) do
    local target = fs.combine(M.ROOT, c.path)
    local old = readFile(target)
    if old then writeFile(fs.combine(M.ROOT, "backup/" .. c.path), old) end
    writeFile(target, c.data)
  end
  cfg.version, cfg.channel = plan.manifest.version, plan.channel
  cfg.repo = cfg.repo or M.DEFAULT_REPO
  M.saveCfg(cfg)

  if not fs.exists("/startup.lua") then
    writeFile("/startup.lua", 'shell.run("/powercore/core/startup.lua")\n')
  end
  writeFile("/update.lua", 'shell.run("/powercore/services/updates.lua", ...)\n')
end

----------------------------------------------------------------------
-- Dienst
----------------------------------------------------------------------
local Updater = {}
Updater.__index = Updater

function M.new(cfg, hooks)
  hooks = hooks or {}
  return setmetatable({
    cfg = cfg, hooks = hooks, available = false, latest = nil, error = nil,
    lastCheck = -math.huge, lastTry = -math.huge, rebootAt = nil,
  }, Updater)
end

function Updater:_log(level, msg)
  local l = self.hooks.log
  if l and l[level] then l[level](msg) end
end

function Updater:mode() return self.cfg.updateMode == "auto" and "auto" or "manual" end

function Updater:setMode(mode)
  if mode ~= "auto" and mode ~= "manual" then return false, "UNKNOWN_MODE" end
  self.cfg.updateMode = mode
  M.saveCfg(self.cfg)
  self:_log("info", "Update-Modus: " .. mode)
  return true, mode
end

function Updater:interval() return tonumber(self.cfg.updateInterval) or M.DEFAULT_INTERVAL end

--- Kurzinfo fuer Statusmeldungen und Anzeigen
function Updater:summary()
  return { available = self.available, latest = self.latest, current = self.cfg.version,
           mode = self:mode(), installing = self.rebootAt ~= nil }
end

function Updater:check()
  local ok, info = M.quickCheck(self.cfg)
  if not ok then
    self.error = info
    return false, info
  end
  self.error = nil
  if info.available and (not self.available or self.latest ~= info.latest) then
    self:_log("info", ("Update verfuegbar: %s -> %s"):format(tostring(info.current), tostring(info.latest)))
  end
  self.available, self.latest = info.available, info.latest
  return true
end

--- Startet die Installation, sofern gefahrlos moeglich. Der Neustart folgt in loop()/poll().
function Updater:install()
  if self.rebootAt then return false, "ALREADY_INSTALLING" end
  local ok, err = self:check()
  if not ok then return false, err end
  if not self.available then return false, "NO_UPDATE" end
  if self.hooks.canRestart and not self.hooks.canRestart() then return false, "BUSY" end

  local plan, perr = M.prepare(self.cfg)
  if not plan then
    self:_log("error", "Update abgebrochen: " .. tostring(perr))
    return false, perr
  end
  M.apply(self.cfg, plan)
  self.available = false
  self.rebootAt = -1   -- wird beim naechsten poll() auf Zeit + Verzoegerung gesetzt
  self:_log("info", "Update installiert: Version " .. tostring(plan.manifest.version))
  return true, "UPDATING"
end

--- Nicht blockierend; wird regelmaessig mit der aktuellen Zeit aufgerufen.
function Updater:poll(now)
  if self.rebootAt then
    if self.rebootAt < 0 then self.rebootAt = now + M.REBOOT_DELAY end
    if now >= self.rebootAt then os.reboot() end
    return
  end
  if now - self.lastCheck >= self:interval() then
    self.lastCheck = now
    self:check()
  end
  if self.available and self:mode() == "auto" and now - self.lastTry >= M.RETRY_BUSY then
    self.lastTry = now
    local ok, reason = self:install()
    if not ok and reason == "BUSY" then
      self:_log("info", "Update wird aufgeschoben, Geraet ist in Betrieb")
    end
  end
end

--- Gemeinsamer Befehlshandler fuer PCRP-Befehle der Geraete.
--- Gibt handled, ok, info zurueck (handled=false: kein Update-Befehl).
function Updater:command(action, params)
  if action == "UPDATE" then
    local ok, info = self:install()
    return true, ok, info
  elseif action == "UPDATE_CHECK" then
    local ok, err = self:check()
    if not ok then return true, false, err end
    return true, true, self.available and ("AVAILABLE " .. tostring(self.latest)) or "CURRENT"
  elseif action == "UPDATE_MODE" then
    local ok, info = self:setMode(params and params.mode)
    return true, ok, info
  end
  return false
end

function Updater:loop()
  sleep(20)   -- erst starten lassen
  while true do
    local ok, err = pcall(self.poll, self, os.clock())
    if not ok then self:_log("error", "Update-Dienst: " .. tostring(err)) end
    sleep(5)
  end
end

return M
