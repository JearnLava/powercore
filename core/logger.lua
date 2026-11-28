-- powercore.logger: Logdatei plus Konsolenausgabe
local M = {}

local LOG_FILE = "/powercore/logs/powercore.log"
local MAX_SIZE = 64 * 1024
local deviceId = "?"

function M.init(id) deviceId = id or "?" end

local function rotate()
  if fs.exists(LOG_FILE) and fs.getSize(LOG_FILE) > MAX_SIZE then
    if fs.exists(LOG_FILE .. ".old") then fs.delete(LOG_FILE .. ".old") end
    fs.move(LOG_FILE, LOG_FILE .. ".old")
  end
end

local function log(level, msg, c)
  local line = ("[%s] [%s] %s"):format(deviceId, level, msg)
  if term.isColor() then term.setTextColor(c) end
  print(line)
  if term.isColor() then term.setTextColor(colors.white) end
  rotate()
  local f = fs.open(LOG_FILE, "a")
  if f then
    f.writeLine(("%s %s"):format(textutils.formatTime(os.time(), true), line))
    f.close()
  end
end

function M.info(msg)  log("INFO",  msg, colors.white)  end
function M.warn(msg)  log("WARN",  msg, colors.yellow) end
function M.error(msg) log("ERROR", msg, colors.red)    end

return M
