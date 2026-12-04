-- Internet 24 h: Prüfung alle 30 s, Verlauf in 96 Viertelstunden
local URL = "https://www.gstatic.com/generate_204"
local PROBE_MS, ROUTER_MS, TIMEOUT_MS = 30000, 60000, 20000
local SAVE_MS, ALERT_MS = 300000, 45000
local SLOTS, CHUNK, WINDOW = 96, 32, 20
local OFFLINE_AFTER, SLOW_MS, STEP_MS, MAX_CODE = 2, 4000, 100, 78
local SCALE_MS, BUILD_STEP = 4000, 2
local NONE = "-"
local ZERO = "00000000000000000000000000000000"
local GRAY = "44444444444444444444444444444444"

local colors = {green = "#22a05a", yellow = "#c9a400", red = "#e0442c"}
local quality, latency, lastAbs = {}, {}, nil
local cur = {ok = 0, n = 0, sum = 0}
local recent, fails, firstFail, outage = {}, 0, nil, nil
local phase, phaseAt = nil, 0
local netDue, routerDue, saveDue, alertDue = 0, 0, 0, 0
local net, router, lastOutage, lastCheck = nil, "–", nil, nil
local blocked, hint, dirty = false, nil, {}
local strips, bars, cleared, hgt = {}, {}, {}, {}
local loaded, buildPos, view, known, clean = nil, SLOTS + 1, true, 0, 0

local function clock()
  local t = kumiki.datetime()
  return type(t) == "table" and t.year and t or nil
end

local function absSlot(t)
  local y, m = t.year, t.month
  if m <= 2 then y = y - 1 end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * ((m + 9) % 12) + 2) / 5) + t.day - 1
  local days = era * 146097 + yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy - 719468
  return days * SLOTS + math.floor((t.hour * 60 + t.min) / 15)
end

local function idx(abs) return abs % SLOTS + 1 end
local function hhmm(t) return string.format("%02d:%02d", t.hour, t.min) end

local function blank()
  local list = {}
  for i = 1, SLOTS do list[i] = NONE end
  return list
end

local function resetRows()
  known, clean, hgt = 0, 0, {}
  for c = 1, 3 do
    strips[c], bars[c] = GRAY, {}
    for r = 1, 16 do bars[c][r] = ZERO end
  end
end

local function put(s, k, ch) return s:sub(1, k - 1) .. ch .. s:sub(k + 1) end

-- Spalte i: 1 = 0:00, 96 = 23:45
local function paint(i)
  local c, k = math.floor((i - 1) / CHUNK) + 1, (i - 1) % CHUNK + 1
  local q, l = tonumber(quality[i]), latency[i]
  local old, new = strips[c]:sub(k, k), not q and "4" or q == 9 and "1" or q >= 4 and "2" or "3"
  known = known + (new ~= "4" and 1 or 0) - (old ~= "4" and 1 or 0)
  clean = clean + (new == "1" and 1 or 0) - (old == "1" and 1 or 0)
  strips[c] = put(strips[c], k, new)
  local h = l == NONE and 0
    or math.min(16, math.max(1, math.floor((l:byte(1) - 47.5) * STEP_MS / SCALE_MS * 16 + 0.5)))
  local o, rows = hgt[i] or 0, bars[c]
  hgt[i] = h
  for r = 17 - math.max(h, o), 16 - math.min(h, o) do
    rows[r] = put(rows[r], k, h >= 17 - r and "1" or "0")
  end
end

local function build()
  local last = math.min(SLOTS, buildPos + BUILD_STEP - 1)
  for i = buildPos, last do
    if loaded and not cleared[i] and quality[i] == NONE then
      local q, l = loaded:byte(i), loaded:byte(SLOTS + i)
      if q >= 48 and q <= 57 then
        quality[i], latency[i] = string.char(q), l >= 48 and l <= 126 and string.char(l) or NONE
      end
    end
    paint(i)
  end
  buildPos = last + 1
  if buildPos > SLOTS then loaded, cleared, view = nil, {}, true end
end

local function loadHistory()
  quality, latency = blank(), blank()
  resetRows()
  local h, t = kumiki.store.get("h2"), tonumber((kumiki.store.get("t2")))
  if type(h) == "string" and #h == 2 * SLOTS and t then loaded, lastAbs, buildPos = h, t, 1 end
  local o = kumiki.store.get("o2")
  if type(o) == "string" and #o <= 40 then lastOutage = o end
end

local function advanceTo(abs)
  if lastAbs == abs then return end
  if not lastAbs or abs < lastAbs or abs - lastAbs >= SLOTS then
    quality, latency, loaded, cleared, buildPos = blank(), blank(), nil, {}, SLOTS + 1
    resetRows()
  else
    for a = lastAbs + 1, abs do
      local i = idx(a)
      quality[i], latency[i], cleared[i] = NONE, NONE, true
    end
    buildPos = 1
  end
  lastAbs, cur = abs, {ok = 0, n = 0, sum = 0}
  dirty.h, dirty.t = true, true
end

local function recordSlot(ok, ms, t)
  if not t then return end
  advanceTo(absSlot(t))
  cur = {ok = cur.ok + (ok and 1 or 0), n = cur.n + 1, sum = cur.sum + (ok and ms or 0)}
  local i = idx(lastAbs)
  quality[i] = cur.ok == cur.n and "9" or tostring(math.min(8, math.floor(cur.ok / cur.n * 9)))
  latency[i] = cur.ok == 0 and NONE
    or string.char(48 + math.min(MAX_CODE, math.floor(cur.sum / cur.ok / STEP_MS)))
  paint(i)
end

local function flushOne() -- ein Schreibzugriff je Sekunde
  local key = (dirty.h and "h") or (dirty.t and "t") or (dirty.o and "o")
  if not key then return end
  local value = key == "h" and table.concat(quality) .. table.concat(latency)
    or key == "t" and tostring(lastAbs) or lastOutage
  local ok, err = kumiki.store.set(key .. "2", value)
  if ok then dirty[key] = nil else hint = tostring(err) end
end

local function remember(ok, ms)
  table.insert(recent, {ok = ok, ms = ms})
  if #recent > WINDOW then table.remove(recent, 1) end
end

local function stats()
  local okCount, sum = 0, 0
  for _, r in ipairs(recent) do
    if r.ok then okCount, sum = okCount + 1, sum + r.ms end
  end
  return okCount, okCount > 0 and math.floor(sum / okCount + 0.5) or nil
end

local function status()
  if blocked then return "FREIGABE", "muted" end
  if #recent == 0 then return "PRÜFE …", "muted" end
  if fails >= OFFLINE_AFTER then return "OFFLINE", colors.red end
  local okCount, avg = stats()
  if okCount < #recent or (avg and avg > SLOW_MS) then return "INSTABIL", colors.yellow end
  return "STABIL", colors.green
end

-- Stirn: Warnung 0 ms 0/0 100 %, 700 ms dy -6 55 %, 1400 ms 0/0 100 %
local ALERT_MOTION = {{ms = 0, dx = 0, dy = 0, opacity = 100},
  {ms = 700, dx = 0, dy = -6, opacity = 55}, {ms = 1400, dx = 0, dy = 0, opacity = 100}}
-- Wieder da: 0–6000 ms 0/0 100 %, 8000 ms dy -12 0 %
local BACK_MOTION = {{ms = 0, dx = 0, dy = 0, opacity = 100},
  {ms = 6000, dx = 0, dy = 0, opacity = 100}, {ms = 8000, dx = 0, dy = -12, opacity = 0}}

local function showFace(palette, rows, motion, loop, seconds)
  local w, h = #rows[1] * 3, #rows * 3
  local ok, err = kumiki.overlay({items = {
    {type = "sprite", anchor = "forehead", x = -math.floor(w / 2), y = -h, scale = 3,
     palette = palette, frames = {rows}, keyframes = motion, loop = loop},
    {type = "hit", id = "internet", anchor = "forehead", x = -24, y = -h - 8, w = 48, h = h + 16,
     keyframes = motion, loop = loop},
  }}, seconds)
  if not ok then hint = tostring(err) end
end

local function showAlert()
  alertDue = kumiki.millis() + ALERT_MS
  showFace({colors.red, "#ffffff"}, {"000010000", "000111000", "001121100", "001121100",
    "011121110", "011111110", "111121111", "111111111"}, ALERT_MOTION, true, 60)
end

local function tell(id, title, body)
  local ok, err = kumiki.notify({id = id, title = title, body = body})
  if not ok then hint = tostring(err) end
end

local function startOutage()
  local t = firstFail.t
  local since = t and hhmm(t) or "?"
  local id = t and string.format("netz-%04d%02d%02d-%02d%02d", t.year, t.month, t.day, t.hour, t.min)
    or ("netz-m" .. firstFail.at)
  outage = {id = id, since = since, at = firstFail.at}
  tell(id, "Internet weg", "Seit " .. since .. " kein Internet.")
  showAlert()
end

local function endOutage()
  local min = math.floor((kumiki.millis() - outage.at) / 60000 + 0.5)
  local length = min < 1 and "unter 1 Min" or (min .. " Min")
  local t = clock()
  lastOutage, dirty.o = outage.since .. ", " .. length, true
  tell(outage.id, "Internet wieder da", "Ausfall " .. outage.since .. "–" .. (t and hhmm(t) or "?")
    .. ", " .. length .. ". Router: " .. (outage.router or "nicht geprüft") .. ".")
  showFace({colors.green}, {"0000001", "0000011", "1000110", "1101100", "0111000", "0010000"},
    BACK_MOTION, false, 8)
  outage = nil
end

local function probeRouter()
  routerDue = kumiki.millis() + ROUTER_MS
  if not kumiki.local_get("router") then router = "nicht freigegeben"; return end
  phase, phaseAt = "router", kumiki.millis()
end

local function probeNet()
  netDue = kumiki.millis() + PROBE_MS
  blocked = not kumiki.request("GET", URL, "", {})
  if blocked then view = true; return end
  phase, phaseAt = "net", kumiki.millis()
end

local function handleNet(code, err)
  local now, t = kumiki.millis(), clock()
  local ok, ms = not err and code >= 200 and code < 300, now - phaseAt
  net = {ok = ok, code = code, err = err}
  lastCheck = t and string.format("%02d:%02d:%02d", t.hour, t.min, t.sec) or nil
  remember(ok, ms)
  recordSlot(ok, ms, t)
  if ok then
    if outage then endOutage() end
    fails, firstFail = 0, nil
  else
    fails = fails + 1
    if fails == 1 then firstFail = {t = t, at = now} end
    if fails == OFFLINE_AFTER then startOutage() end
  end
  if not ok or now >= routerDue then probeRouter() end
end

local function finish(code, err)
  local which = phase
  phase = nil
  if which == "net" then
    handleNet(code, err)
  else
    router = (not err and code == 200) and "erreichbar" or "keine Antwort"
    if outage then outage.router = router end
  end
  view = true
end

local function charts(items)
  for c = 1, 3 do
    local x, row = 16 + (c - 1) * CHUNK * 3, strips[c]
    items[#items + 1] = {type = "sprite", x = x, y = 248, scale = 3,
      palette = {colors.green, colors.yellow, colors.red, "muted"}, frames = {{row, row, row, row, row, row}}}
    items[#items + 1] = {type = "sprite", x = x, y = 320, scale = 3, palette = {"accent"}, frames = {bars[c]}}
  end
  if lastAbs then
    local x = 16 + (idx(lastAbs) - 1) * 3 + 1
    items[#items + 1] = {type = "line", x = x, y = 242, x2 = x, y2 = 290, color = "text"}
  end
end

local function footer()
  if blocked then return "Netzfreigabe www.gstatic.com fehlt" end
  if hint then return hint end
  if not lastCheck then return "Uhr nicht synchron" end
  return "Stand " .. lastCheck
end

local function draw()
  local word, color = status()
  local okCount, avg = stats()
  local http = not net and "–" or net.ok and "OK (" .. net.code .. ")" or net.err and "Fehler" or "Status " .. net.code
  local items = {
    {type = "rect", x = 276, y = 40, w = 28, h = 28, color = color},
    {type = "line", x = 16, y = 214, x2 = 304, y2 = 214, color = "muted"},
    {type = "hit", id = "pruefen", x = 0, y = 0, w = 320, h = 480},
  }
  local function text(x, y, size, value, tone)
    items[#items + 1] = {type = "text", x = x, y = y, size = size, color = tone or "text", text = value}
  end
  charts(items)
  text(16, 14, 2, "INTERNET 24 H", "muted")
  text(16, 40, 4, word, color)
  text(16, 86, 2, "Qualität: " .. (#recent > 0 and math.floor(okCount / #recent * 100 + 0.5) .. " %" or "–"))
  text(16, 112, 2, "HTTP: " .. http)
  text(16, 136, 2, "Antwort: " .. (avg and avg .. " ms" or "–"))
  text(16, 160, 2, "Router: " .. router)
  text(16, 184, 2, "Ausfall: " .. (outage and "seit " .. outage.since or lastOutage or "keiner"))
  text(16, 226, 2, "VERFÜGBARKEIT", "muted")
  for n = 0, 4 do text(16 + n * 70, 272, 1, tostring(n * 6), "muted") end
  text(16, 298, 2, "ANTWORT 0–4000 ms", "muted")
  text(16, 384, 2, known > 0 and "24 h störungsfrei: " .. math.floor(clean / known * 100 + 0.5) .. " %"
    or "24 h: noch keine Daten")
  text(16, 412, 1, (known - clean) .. " Viertelstunden mit Aussetzern", "muted")
  text(16, 434, 1, footer(), "muted")
  text(16, 456, 1, "Antippen: jetzt prüfen", "muted")
  kumiki.canvas({items = items})
end

-- Zeichnen nur in on_tick (Rechenlimit)
function on_start()
  loadHistory()
  probeNet()
end

function on_theme() view = true end

function on_tick()
  local now = kumiki.millis()
  if phase and now - phaseAt > TIMEOUT_MS then
    finish(0, "Zeitüberschreitung")
  elseif not phase and now >= netDue then
    probeNet()
  end
  if view then view = false; draw() elseif buildPos <= SLOTS then build() end
  if outage and now >= alertDue then showAlert() end
  if now >= saveDue then saveDue, dirty.h = now + SAVE_MS, lastAbs ~= nil end
  flushOne()
end

function on_http(code, body, err)
  if phase then finish(code, err) end
end

function on_tap(x, y, id)
  if id == "pruefen" and not phase then
    hint = nil
    probeNet()
  end
end
