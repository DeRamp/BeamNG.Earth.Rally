-- earthRally/lineStats: what a stage's line says about itself -- how many corners the co-driver will call on it, and
-- how much height it gains and loses -- from the line's own points, with nothing from the game (the offline tests
-- run it).
--
-- Worked out once, when a line is saved (the end of a recce, the end of an auto recce), and kept in the line's own
-- file. Not worked out when the page asks: the menu re-reads a stage every two seconds while its page is open, and
-- the longest line in the user's set resamples to about 9,800 samples. events.lineFigures reads the kept figures
-- back, and works them out once for a line saved by a version before this one.
--
-- The corner count is the co-driver's own count, not an approximation of it: stageWriter.stageCorners is the
-- function that decides which corners the notebook gets -- one pacenote per corner -- and this calls that one
-- function. The stretch measured is the stage itself, its start control to its flying finish, so all four tiles on
-- the stage page describe the same piece of road.
--
-- What this cannot have that a run has: a run puts the line into the game's coordinates and finds its controls
-- again there (runner.lua project()), while this reads the line as it was stored and uses a flat frame about its
-- first point, as runner.lua's own stageLatLon does. The corner pass reads shape rather than position, so the two
-- agree on the user's lines (measured against the corner counts the game itself recorded), but a corner right on
-- the edge of being called could fall either way between them.
local geo = require('earthRally/geo')
local writer = require('earthRally/stageWriter')

local M = {}

-- The figures' own version, kept with them (`figures`): a line's saved figures are read back only when they are of
-- this version, and worked out again otherwise (events.lineFigures). 2: chicanes counted as one corner, as they are
-- one note (1.5.0). 3: long sweepers counted (pacenotes.sweepers). 4: open sixes, and the rest of a long bend
-- either side of a corner in it, counted as sweepers (1.6.2). 5: map-drawn bends (pacenotes.kinkSweepers), a corner
-- the stage starts in, and a line's out-and-backs dropped (geo.foldBacks). 6: one corner finder over the fitted
-- curvature (pacenotes.findCorners, the pacenote rebuild). A line saved before has no `figures` and
-- is counted again on its first look.
M.VERSION = 6

M.CONTROL_OFF_LINE_M = 200  -- a start or finish control further than this from the line is not on it (runner.lua's
                            -- own rule where it cuts a line round a stage: stageLatLon)

-- (a flat frame of metres about lat0, lon0 -- east and north, as runner.lua's stageLatLon makes it)
local function frameAt(lat0, lon0)
  return function(lat, lon)
    return { x = geo.metres(lat0, lon0, lat0, lon) * (lon < lon0 and -1 or 1),
             y = geo.metres(lat0, lon0, lat, lon0) * (lat < lat0 and -1 or 1) }
  end
end

-- The line in a flat frame about its first point, and the stage along it: its start control to its flying finish,
-- where those lie on the line. A finish that does not come at least 100 m after the start means neither control was
-- found on this line, and then the stage is the whole of it (runner.lua stageLatLon, the same rule). nil for a line
-- with nothing to measure.
local function stageSpan(points, stage)
  -- (two points are a line and measure as one: a straight, with no corners on it)
  if type(points) ~= 'table' or #points < 2 then return nil end
  -- (as the run reads it: a line doubling back on itself has the excursion dropped, runner.lua stageLatLon)
  points = geo.dropFoldBacks(points)
  local xy = frameAt(points[1][1], points[1][2])
  local line = {}
  for i, p in ipairs(points) do
    local q = xy(p[1], p[2])
    q.z, q.gap = p[3], p[4] == 1 or nil
    line[i] = q
  end
  local cum = geo.cumulative(line)
  local total = cum[#cum]
  -- A line of no length is the only one with nothing to say. Anything else gets a number, even a 50 m service
  -- route that an organiser's file lists among the stages: it has 0 corners, which is true of it, and the stage
  -- page's dash goes on meaning one thing only -- there is no line here.
  if total <= 0 then return nil end
  local ctl = (stage and stage.controls) or {}
  local function at(c, default)
    if not c or not c.lat then return default end
    local _, _, s, off = geo.locate(line, cum, xy(c.lat, c.lon))
    if off > M.CONTROL_OFF_LINE_M then return default end
    return s
  end
  local startM, finishM = at(ctl.start, 0), at(ctl.ff, total)
  if finishM <= startM + 100 then startM, finishM = 0, total end
  return line, cum, startM, finishM
end

-- The figures for a line as its file holds it.
--   points   { { lat, lon, alt, 1 }... } (the recce and matched files' own shape; a fourth 1 means "no road on the
--            map here", so no notes and no corners counted along there)
--   stage    the event's stage, for its controls. Without it, or with controls that are not on the line, the whole
--            line is taken as the stage -- the same fallback the runner makes.
-- Returns { corners = n, gainM = m, lossM = m }, or nil when there is no line to measure. gainM and lossM are
-- absent when the line carries no height (geo.rise): then the stage page's two height tiles are dashes while its
-- Corners tile is still a number, which is the honest pair of answers.
function M.of(points, stage)
  local line, cum, startM, finishM = stageSpan(points, stage)
  if not line then return nil end
  local total = cum[#cum]

  -- the stretches with no road on the map: the run calls no notes along them, so no corners are counted there
  -- either (runner.lua builds these same ranges from these same flags before it builds the stage)
  local mute, from = {}, nil
  for i, p in ipairs(line) do
    if p.gap then from = from or cum[i]
    elseif from then mute[#mute + 1] = { from - writer.MUTE_PAD_M, cum[i] + writer.MUTE_PAD_M } from = nil end
  end
  if from then mute[#mute + 1] = { from - writer.MUTE_PAD_M, total } end

  local corners = writer.stageCorners(line, cum, { startM = startM, finishM = finishM, mute = mute })
  local out = { corners = #corners, figures = M.VERSION }
  local gain, loss = geo.rise(geo.slice(line, cum, startM, finishM))
  if gain then
    out.gainM = math.floor(gain * 10 + 0.5) / 10
    out.lossM = math.floor(loss * 10 + 0.5) / 10
  end
  return out
end

M.SHAPE_SAMPLES = 120    -- points in a stage's shape: enough for the stage page's drawing, small enough to send for
                         -- every row of a rally's stage list

-- The stage's shape for the menu's drawings (docs/mockups-ui-revamp/plan.html: the isometric route on the stage
-- list and the stage page, the height profile on the stage page): the stage (start control to flying finish) sampled
-- evenly, in metres east (x) and north (y) of its first point, and its height (z) at each sample. z is absent when
-- the line carries no height (no z anywhere, or every z the same), so a drawing never invents a climb.
-- Returns { lengthM, x = {...}, y = {...}, z = {...} | nil }, or nil when there is no line to draw.
function M.shape(points, stage, n)
  local line, cum, startM, finishM = stageSpan(points, stage)
  if not line then return nil end
  n = n or M.SHAPE_SAMPLES
  local x, y, z = {}, {}, {}
  local first, varied = nil, false
  local p0 = geo.pointAt(line, cum, startM)
  for k = 1, n do
    local s = startM + (finishM - startM) * (k - 1) / (n - 1)
    local p = geo.pointAt(line, cum, s)
    x[k] = math.floor((p.x - p0.x) + 0.5)
    y[k] = math.floor((p.y - p0.y) + 0.5)
    if p.z then
      z[k] = math.floor(p.z * 10 + 0.5) / 10
      if first == nil then first = z[k] elseif z[k] ~= first then varied = true end
    end
  end
  if not varied then return { lengthM = math.floor((finishM - startM) + 0.5), x = x, y = y } end
  -- (a sample with no height, where the line has a point without one, takes its nearest sample's: geo.rise skips
  --  such points, so the stage page's Climb and Descent and its profile come from the same heights)
  local known = {}
  for k = 1, n do known[k] = z[k] end
  for k = 1, n do
    if known[k] == nil then
      for d = 1, n do
        local v = known[k - d] or known[k + d]
        if v then z[k] = v break end
      end
    end
  end
  return { lengthM = math.floor((finishM - startM) + 0.5), x = x, y = y, z = z }
end

return M
