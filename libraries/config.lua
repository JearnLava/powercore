-- powercore.config: Konfiguration laden und speichern
local M = {}

M.ROOT = "/powercore"
M.DEVICE_FILE = M.ROOT .. "/config/device.cfg"

local function readTable(path)
  if not fs.exists(path) then return nil end
  local f = fs.open(path, "r")
  local data = f.readAll(); f.close()
  return textutils.unserialize(data)
end

local function writeTable(path, tbl)
  -- erst in Temp-Datei schreiben, damit bei Absturz nichts kaputtgeht
  local tmp = path .. ".tmp"
  local f = fs.open(tmp, "w")
  f.write(textutils.serialize(tbl)); f.close()
  if fs.exists(path) then fs.delete(path) end
  fs.move(tmp, path)
end

function M.loadDevice() return readTable(M.DEVICE_FILE) end
function M.saveDevice(cfg) writeTable(M.DEVICE_FILE, cfg) end

--- Allgemeine Konfigurationsdateien unter /powercore/config/<name>.cfg
function M.load(name) return readTable(M.ROOT .. "/config/" .. name .. ".cfg") end
function M.save(name, tbl) writeTable(M.ROOT .. "/config/" .. name .. ".cfg", tbl) end

return M
