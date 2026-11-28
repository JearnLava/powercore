-- PCRP - POWERCORE Remote Protocol, Version 1
-- Nachrichtenformat (Lua-Tabelle, per rednet uebertragen):
--   v       Protokollversion
--   id      Kennung des Senders (z. B. GA-01)
--   devType GENERATOR | HALL | SCADA
--   type    HELLO | HEARTBEAT | STATUS | ALARM | COMMAND | ACK
--   seq     fortlaufende Sequenznummer des Senders
--   ts      Zeitstempel (os.epoch "utc", ms)
--   to      Kennung des Empfaengers (optional, z. B. bei HELLO-Broadcast)
--   data    Dateninhalt (Tabelle)
local M = {}

M.VERSION  = 1
M.PROTOCOL = "PCRP"

M.TYPES = { HELLO = true, HEARTBEAT = true, STATUS = true, ALARM = true, COMMAND = true, ACK = true }
M.DEVICE_TYPES = { GENERATOR = true, HALL = true, SCADA = true }

-- Wer darf sich bei wem anmelden?
M.ACCEPTS = { HALL = { GENERATOR = true }, SCADA = { HALL = true } }

-- Zeiten in Sekunden
M.HELLO_INTERVAL     = 5
M.HEARTBEAT_INTERVAL = 5
M.STATUS_INTERVAL    = 2
M.LINK_TIMEOUT       = 15   -- danach COMM-LOST
M.COMMAND_TIMEOUT    = 8    -- Gesamtzeit fuer einen Befehl
M.FORWARD_TIMEOUT    = 4    -- Hallencomputer wartet so lange auf den Generator

function M.new(id, devType, msgType, seq, to, data)
  return {
    v = M.VERSION, id = id, devType = devType, type = msgType,
    seq = seq, ts = os.epoch and os.epoch("utc") or 0,
    to = to, data = data or {},
  }
end

--- Prueft eine empfangene Nachricht. Gibt ok, fehlermeldung zurueck.
function M.validate(msg)
  if type(msg) ~= "table" then return false, "keine Tabelle" end
  if msg.v ~= M.VERSION then return false, "Protokollversion " .. tostring(msg.v) end
  if not M.TYPES[msg.type] then return false, "unbekannter Typ" end
  if type(msg.id) ~= "string" then return false, "Kennung fehlt" end
  if not M.DEVICE_TYPES[msg.devType] then return false, "unbekannter Geraetetyp" end
  if type(msg.seq) ~= "number" then return false, "Sequenznummer fehlt" end
  if type(msg.data) ~= "table" then return false, "Daten fehlen" end
  return true
end

return M
