-- POWERCORE Installer v1.0
-- Start auf einem frischen Computer, z. B.:
--   wget run https://raw.githubusercontent.com/<USER>/<REPO>/<KANAL>/installer/installer.lua
-- Passe REPO und CHANNEL unten an dein GitHub-Repository an.

local REPO    = "JearnLava/powercore"   -- GitHub "user/repo"
local CHANNEL = "main"                  -- Branch: main (jetzt), spaeter stable | beta | development
local ROOT    = "/powercore"
local VERSION = "1.0.0"

local BASE = ("https://raw.githubusercontent.com/%s/%s/"):format(REPO, CHANNEL)

----------------------------------------------------------------------
-- Hilfsfunktionen
----------------------------------------------------------------------
local function color(c) if term.isColor() then term.setTextColor(c) end end
local function say(text, c)
  color(c or colors.white); print(text); color(colors.white)
end
local function fail(msg)
  say("[FEHLER] " .. msg, colors.red)
  error("Installation abgebrochen", 0)
end

local function ask(prompt, default, validator)
  while true do
    write(prompt .. (default and (" [" .. default .. "]") or "") .. ": ")
    local input = read()
    if input == "" and default then input = default end
    if input ~= "" then
      if not validator then return input end
      local ok, err = validator(input)
      if ok then return input end
      say("  " .. (err or "Ungueltige Eingabe"), colors.orange)
    end
  end
end

----------------------------------------------------------------------
-- Schritt 1: Systempruefung
----------------------------------------------------------------------
local function systemCheck()
  say("[1/6] Systempruefung ...", colors.cyan)
  local problems = {}
  if not http then
    problems[#problems + 1] = "HTTP-API fehlt (in der CC:Tweaked-Config aktivieren)"
  elseif http.checkURL then
    local ok, err = http.checkURL(BASE)
    if not ok then problems[#problems + 1] = "GitHub nicht erreichbar: " .. tostring(err) end
  end
  for _, api in ipairs({ "fs", "term", "peripheral", "textutils", "settings", "rednet", "parallel" }) do
    if not _G[api] then problems[#problems + 1] = "API fehlt: " .. api end
  end
  if fs.getFreeSpace("/") < 100000 then problems[#problems + 1] = "Weniger als 100 kB freier Speicher" end

  local modem = peripheral.find("modem", function(_, m) return not m.isWireless() end)
  if modem then
    say("  Wired Modem erkannt", colors.lime)
  else
    say("  Hinweis: Kein Wired Modem gefunden (kann spaeter angeschlossen werden)", colors.yellow)
  end

  if #problems > 0 then
    for _, p in ipairs(problems) do say("  - " .. p, colors.red) end
    fail("Systempruefung fehlgeschlagen")
  end
  say("  OK", colors.lime)
end

----------------------------------------------------------------------
-- Download
----------------------------------------------------------------------
local function download(path)
  local response, err = http.get(BASE .. path)
  if not response then return nil, err end
  local data = response.readAll()
  response.close()
  return data
end

local function loadManifest()
  local data, err = download("manifest.lua")
  if not data then fail("manifest.lua nicht ladbar: " .. tostring(err)) end
  local fn = load(data, "manifest", "t", {})
  if not fn then fail("manifest.lua fehlerhaft") end
  return fn()
end

----------------------------------------------------------------------
-- Schritt 3/4: Gerätetyp und Konfiguration
----------------------------------------------------------------------
local TYPES = {
  { key = "GENERATOR", label = "Generator",  desc = "Einzelnen Generator verwalten",   pattern = "^G%u%-%d%d$",   example = "GA-01" },
  { key = "HALL",      label = "Halle",      desc = "Mehrere Generatoren verwalten",   pattern = "^GW%u%-%d%d$",  example = "GWA-01" },
  { key = "SCADA",     label = "SCADA",      desc = "Gesamtes Kraftwerk ueberwachen",  pattern = "^KWS%-%d%d$",   example = "KWS-01" },
}

local function chooseType()
  say("")
  say("POWERCORE SETUP - Geraetetyp", colors.cyan)
  for i, t in ipairs(TYPES) do
    say(("  %d) %-10s %s"):format(i, t.label, t.desc))
  end
  local n = tonumber(ask("Auswahl (1-3)", nil, function(v)
    local x = tonumber(v)
    if x and TYPES[x] then return true end
    return false, "Bitte 1, 2 oder 3 eingeben"
  end))
  return TYPES[n]
end

local function configure(deviceType, version)
  say("")
  say("[4/6] Geraet konfigurieren", colors.cyan)

  local id = ask("Kennung (z. B. " .. deviceType.example .. ")", nil, function(v)
    v = v:upper()
    if v:match(deviceType.pattern) then return true end
    return false, "Format ungueltig, Beispiel: " .. deviceType.example
  end):upper()

  local cfg = {
    version     = version,
    channel     = CHANNEL,
    repo        = REPO,
    deviceId    = id,
    deviceType  = deviceType.key,
    name        = ask("Anzeigename", id),
    computerId  = os.getComputerID(),  -- technische CC-ID, getrennt von der Kennung
  }

  if deviceType.key == "GENERATOR" then
    cfg.hall = id:match("^G(%u)%-")
    cfg.parent = ask("Uebergeordneter Hallencomputer", "GW" .. cfg.hall .. "-01", function(v)
      if v:upper():match("^GW%u%-%d%d$") then return true end
      return false, "Format: GWA-01"
    end):upper()
  elseif deviceType.key == "HALL" then
    cfg.hall = id:match("^GW(%u)%-")
    cfg.parent = ask("Zentrale SCADA", "KWS-01", function(v)
      if v:upper():match("^KWS%-%d%d$") then return true end
      return false, "Format: KWS-01"
    end):upper()
  else
    cfg.halls = {}
  end
  return cfg
end

----------------------------------------------------------------------
-- Ablauf
----------------------------------------------------------------------
term.clear(); term.setCursorPos(1, 1)
say("POWERCORE Installer " .. VERSION .. "  [" .. CHANNEL .. "]", colors.yellow)
say("")

systemCheck()

say("[2/6] Manifest laden ...", colors.cyan)
local manifest = loadManifest()
say("  Version im Repository: " .. tostring(manifest.version), colors.lime)

say("[3/6] Geraetetyp waehlen", colors.cyan)
local deviceType = chooseType()
local cfg = configure(deviceType, manifest.version)

say("")
say("Zusammenfassung:", colors.cyan)
say("  Kennung:  " .. cfg.deviceId)
say("  Typ:      " .. cfg.deviceType)
say("  Name:     " .. cfg.name)
if cfg.parent then say("  Parent:   " .. cfg.parent) end
if ask("Installieren? (j/n)", "j"):lower() ~= "j" then fail("Vom Benutzer abgebrochen") end

say("")
say("[5/6] Software herunterladen ...", colors.cyan)
local files = {}
for _, f in ipairs(manifest.common) do files[#files + 1] = f end
for _, f in ipairs(manifest.profiles[deviceType.key] or {}) do files[#files + 1] = f end

for _, dir in ipairs({ "config", "database", "logs" }) do
  fs.makeDir(fs.combine(ROOT, dir))
end

for i, path in ipairs(files) do
  local data, err = download(path)
  if not data then fail(("Download fehlgeschlagen: %s (%s)"):format(path, tostring(err))) end
  local f = fs.open(fs.combine(ROOT, path), "w")
  f.write(data); f.close()
  say(("  [%d/%d] %s"):format(i, #files, path))
end

say("[6/6] Konfiguration speichern ...", colors.cyan)
local f = fs.open(fs.combine(ROOT, "config/device.cfg"), "w")
f.write(textutils.serialize(cfg)); f.close()

-- Autostart und 'update'-Befehl
local s = fs.open("/startup.lua", "w")
s.write('shell.run("/powercore/core/startup.lua")\n'); s.close()
local u = fs.open("/update.lua", "w")
u.write('shell.run("/powercore/services/updates.lua", ...)\n'); u.close()
if os.setComputerLabel then os.setComputerLabel(cfg.deviceId) end

say("")
say("Installation abgeschlossen. Neustart in 3 s ...", colors.lime)
sleep(3)
os.reboot()
