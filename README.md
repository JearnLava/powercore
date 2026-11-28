# POWERCORE

Modulares Kraftwerksmanagementsystem (SCADA) für Minecraft mit Create: Power Grid und CC:Tweaked.

Ebenen: Generatorcomputer (`GA-01`) → Hallencomputer (`GWA-01`) → Zentrale SCADA (`KWS-01`), verbunden über Wired Modems und das eigene Protokoll PCRP.

## Installation

Auf einem frischen CC:Tweaked-Computer (HTTP muss aktiviert sein):

```
wget run https://raw.githubusercontent.com/<USER>/<REPO>/main/installer/installer.lua
```

Der Installer prüft das System, lädt die Dateien laut `manifest.lua`, fragt Gerätetyp und Kennung ab und richtet den Autostart ein.

## Stand

- Phase 1 Grundlagen (Installer, Konfiguration, Kennungen)
- Phase 3 Netzwerk (PCRP, Geräteerkennung, Heartbeats, Befehle)
- Offen: UI-Engine, Generator-, Hallen- und SCADA-Module
