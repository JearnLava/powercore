-- POWERCORE Update Service (Kommando 'update')
--   update               installiert Aenderungen, danach Neustart
--   update check         zeigt nur, was sich aendern wuerde
--   update status        zeigt Version, Kanal und Update-Modus
--   update mode auto     Updates automatisch installieren
--   update mode manual   Updates nur auf Befehl installieren (Standard)
--   update <branch>      Kanal wechseln (main, stable, beta, development) und aktualisieren
--
-- Kennung, Geraetetyp und alle Dateien in config/, database/ und logs/ bleiben erhalten.
-- Erststart auf Geraeten ohne dieses Kommando:
--   wget run https://raw.githubusercontent.com/JearnLava/powercore/main/services/updates.lua
package.path = "/powercore/?.lua;" .. package.path

local args = { ... }

local function say(text, c)
  if term and term.isColor and term.isColor() and c then term.setTextColor(c) end
  print(text)
  if term and term.isColor and term.isColor() then term.setTextColor(colors.white) end
end

local function fail(msg)
  say("[FEHLER] " .. msg, colors.red)
end

-- Bibliothek laden; auf Geraeten ohne Updater-Bibliothek zuerst von GitHub holen
local function loadLibrary()
  local ok, lib = pcall(require, "libraries.updater")
  if ok then return lib end
  if not http then return nil, "HTTP-API ist deaktiviert" end
  local text
  local cfgFile = fs.exists("/powercore/config/device.cfg") and fs.open("/powercore/config/device.cfg", "r")
  local cfg = cfgFile and textutils.unserialize(cfgFile.readAll()) or {}
  if cfgFile then cfgFile.close() end
  local url = ("https://raw.githubusercontent.com/%s/%s/libraries/updater.lua?t=%s"):format(
    cfg.repo or "JearnLava/powercore", cfg.channel or "main", tostring(os.epoch and os.epoch("utc") or 0))
  local r = http.get(url)
  if not r then return nil, "libraries/updater.lua nicht ladbar" end
  text = r.readAll(); r.close()
  if not load(text, "=libraries/updater.lua") then return nil, "libraries/updater.lua fehlerhaft" end
  local f = fs.open("/powercore/libraries/updater.lua", "w")
  f.write(text); f.close()
  package.loaded["libraries.updater"] = nil
  local ok2, lib2 = pcall(require, "libraries.updater")
  if not ok2 then return nil, tostring(lib2) end
  return lib2
end

local function main()
  local updater, lerr = loadLibrary()
  if not updater then fail(lerr) return end

  local cfg = updater.loadCfg()
  if not cfg then
    fail("Kein POWERCORE-Geraet eingerichtet. Zuerst den Installer ausfuehren.")
    return
  end

  -- Einstellungen und Status
  if args[1] == "status" then
    say(("Geraet:   %s (%s)"):format(tostring(cfg.deviceId), cfg.deviceType))
    say(("Version:  %s   Kanal: %s"):format(tostring(cfg.version), tostring(cfg.channel or updater.DEFAULT_CHANNEL)))
    say("Modus:    " .. (cfg.updateMode == "auto" and "automatisch" or "manuell"))
    local ok, info = updater.quickCheck(cfg)
    if ok then
      say(info.available and ("Update verfuegbar: " .. tostring(info.latest)) or "Bereits aktuell.",
        info.available and colors.yellow or colors.lime)
    else
      fail(info)
    end
    return
  elseif args[1] == "mode" then
    if args[2] ~= "auto" and args[2] ~= "manual" then
      fail("Benutzung: update mode auto | manual")
      return
    end
    cfg.updateMode = args[2]
    updater.saveCfg(cfg)
    say("Update-Modus: " .. (args[2] == "auto" and "automatisch" or "manuell"), colors.lime)
    return
  end

  local checkOnly, branch = false, nil
  for _, a in ipairs(args) do
    if a == "check" then checkOnly = true else branch = a end
  end
  local channel = branch or cfg.channel or updater.DEFAULT_CHANNEL

  say(("POWERCORE Update  [%s] %s  Kanal: %s"):format(cfg.deviceId or "?", cfg.deviceType, channel), colors.yellow)
  local plan, err = updater.prepare(cfg, channel)
  if not plan then fail(err) return end
  say(("Installiert: %s   Verfuegbar: %s"):format(tostring(cfg.version), tostring(plan.manifest.version)))

  if #plan.changes == 0 and not plan.versionChanged then
    say("Bereits aktuell.", colors.lime)
    return
  end
  say(#plan.changes .. " Datei(en) geaendert:")
  for _, c in ipairs(plan.changes) do say("  " .. c.path) end
  if checkOnly then
    say("Nur Pruefung, nichts installiert. Mit 'update' installieren.", colors.cyan)
    return
  end

  updater.apply(cfg, plan)
  say("Update installiert: Version " .. tostring(plan.manifest.version), colors.lime)
  say("Neustart in 3 s ...", colors.cyan)
  sleep(3)
  os.reboot()
end

main()
