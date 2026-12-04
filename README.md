# Kumiki-Widgets

Eigene Lua-Widgets für den Kumiki-Schreibtischbegleiter (Firmware 0.23.1, Hochformat 320 × 480).
Referenz: https://kumiki.xyz/entwickler/lua/

## internetmonitor – „Internet 24 h“

Prüft alle 30 s die Internetverbindung (HTTPS auf `www.gstatic.com/generate_204`) und zeigt STABIL, INSTABIL oder OFFLINE, Qualität der letzten 10 Minuten, Antwortzeit und den Verlauf der letzten 24 Stunden in 96 Viertelstunden. Ein lokales Leseziel auf die FRITZ!Box (`/jason_boxinfo.xml`) unterscheidet „Internet weg“ von „Router weg“. Bei einem Ausfall erscheint ein Warndreieck an der Stirn (antippen öffnet das Widget) und eine Mitteilung mit fester ID je Ausfall.

Freigaben auf der Geräteseite: Netz `www.gstatic.com`, lokales Ziel „FRITZ!Box erreichbar“ (z. B. `http://192.168.1.1`), Gesichtsebene, Mitteilungen.

### Packen

```bash
cd internetmonitor && zip -X ../internetmonitor.zip widget.json main.lua
```

Die ZIP auf der Geräteseite unter „Widgets“ hochladen.

### Grenzen, die das Gerät durchsetzt

- `main.lua` höchstens 12 KiB, ZIP höchstens 32 KiB
- Szene höchstens 32 Elemente und 4096 Sprite-Pixel, Sprites höchstens 32 × 32
- nur ein Abruf gleichzeitig
- knappe Rechengrenze je Ereignis („Lua: Ausführungslimit erreicht“, die Zeilenangabe zählt ab Funktionsbeginn). Version 1.0.3 bleibt bei höchstens rund 1 100 Lua-Schritten je Ereignis: Gezeichnet wird nur in `on_tick`, der Verlauf wird portionsweise aufgebaut.
