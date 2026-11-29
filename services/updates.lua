-- POWERCORE Update Service
--   update            laedt Aenderungen und installiert sie, danach Neustart
--   update check      zeigt nur, was sich aendern wuerde
--   update <branch>   wechselt den Kanal (main, stable, beta, development) und aktualisiert
--
-- Kennung, Geraetetyp und alle Dateien in config/, database/ und logs/ bleiben erhalten.
-- Erststart auf Geraeten ohne Updater:
--   wget run https://raw.githubusercontent.com/JearnLava/powercore/main/services/updates.lua
local ROOT = "/powercore"
local DEFAULT_REPO = "JearnLava/powercore"
local DEFAULT_CHANNEL = "main"

local args = { ... }

local function say(text, c)
  if term and term.isColor and term.isColor() and c then term.setTextColor(c) end
  print(text)
  if term and term.isColor and term.isColor() then term.setTextColor(colors.white) end
end

local function fail(msg)
  say("[FEHLER] " .. msg, colors.red)
  return false
end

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

local function main()
  -- Gesicherte Konfiguration lesen
  local cfgText = readFile(ROOT .. "/config/device.cfg")
  local cfg = cfgText and textutils.unserialize(cfgText)
  if type(cfg) ~= "table" or not cfg.deviceType then
    return fail("Kein POWERCORE-Geraet eingerichtet. Zuerst den Installer ausfuehren.")
  end

  local checkOnly, branch = false, nil
  for _, a in ipairs(args) do
    if a == "check" then checkOnly = true else branch = a end
  end
  local repo = cfg.repo or DEFAULT_REPO
  local channel = branch or cfg.channel or DEFAULT_CHANNEL
  local base = ("https://raw.githubusercontent.com/%s/%s/"):format(repo, channel)

  if not http then return fail("HTTP-API ist deaktiviert") end

  local stamp = tostring(os.epoch and os.epoch("utc") or os.clock())
  local function download(path)
    -- Zeitstempel umgeht den Zwischenspeicher von GitHub
    local r, err = http.get(base .. path .. "?t=" .. stamp)
    if not r then return nil, err end
    local data = r.readAll(); r.close()
    return data
  end

  say(("POWERCORE Update  [%s] %s  Kanal: %s"):format(cfg.deviceId or "?", cfg.deviceType, channel), colors.yellow)

  local manifestText, err = download("manifest.lua")
  if not manifestText then return fail("manifest.lua nicht ladbar: " .. tostring(err)) end
  local mf = load(manifestText, "=manifest", "t", {})
  local okm, manifest = pcall(mf or function() error("defekt") end)
  if not okm or type(manifest) ~= "table" then return fail("manifest.lua ist fehlerhaft") end

  say(("Installiert: %s   Verfuegbar: %s"):format(tostring(cfg.version), tostring(manifest.version)))

  -- Alle Dateien erst laden und pruefen, bevor irgendetwas ersetzt wird
  local files = {}
  for _, f in ipairs(manifest.common) do files[#files + 1] = f end
  for _, f in ipairs(manifest.profiles[cfg.deviceType] or {}) do files[#files + 1] = f end

  local changes = {}
  for _, path in ipairs(files) do
    local data, derr = download(path)
    if not data then return fail(("%s nicht ladbar: %s"):format(path, tostring(derr))) end
    if #data == 0 then return fail(path .. " ist leer") end
    if path:match("%.lua$") then
      local chunk, serr = load(data, "=" .. path)
      if not chunk then return fail(("%s hat einen Syntaxfehler: %s"):format(path, tostring(serr))) end
    end
    if readFile(fs.combine(ROOT, path)) ~= data then
      changes[#changes + 1] = { path = path, data = data }
    end
  end

  local versionChanged = cfg.version ~= manifest.version or cfg.channel ~= channel
  if #changes == 0 and not versionChanged then
    say("Bereits aktuell.", colors.lime)
    return true, "current"
  end

  say(#changes .. " Datei(en) geaendert:")
  for _, c in ipairs(changes) do say("  " .. c.path) end
  if checkOnly then
    say("Nur Pruefung, nichts installiert. Mit 'update' installieren.", colors.cyan)
    return true, "checked"
  end

  -- Installieren; alte Dateien landen in /powercore/backup
  for _, c in ipairs(changes) do
    local target = fs.combine(ROOT, c.path)
    local old = readFile(target)
    if old then writeFile(fs.combine(ROOT, "backup/" .. c.path), old) end
    writeFile(target, c.data)
  end

  cfg.version, cfg.channel, cfg.repo = manifest.version, channel, repo
  writeFile(ROOT .. "/config/device.cfg", textutils.serialize(cfg))

  -- Autostart und 'update'-Befehl sicherstellen
  if not fs.exists("/startup.lua") then
    writeFile("/startup.lua", 'shell.run("/powercore/core/startup.lua")\n')
  end
  writeFile("/update.lua", 'shell.run("/powercore/services/updates.lua", ...)\n')

  say("Update installiert: Version " .. tostring(manifest.version), colors.lime)
  return true, "updated"
end

local ok, result = main()
if ok and result == "updated" then
  say("Neustart in 3 s ...", colors.cyan)
  sleep(3)
  os.reboot()
end
