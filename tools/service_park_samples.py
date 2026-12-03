#!/usr/bin/env python3
"""Service park samples: the service park generator (mod/.../earthRally/servicePark.lua) run outside the game on the
real ground round every service, overnight and start of a rally pack, drawn as one HTML page to look over.

    pip install lupa pyarrow pillow
    python tools/service_park_samples.py "C:/.../ARA Nationals 2026" --out samples.html
    python tools/service_park_samples.py dist/earth_rally-1.11.1-alpha.zip --out samples.html

The pack is a folder with events/*.json, or a release zip with the pack inside. Its stops are read by the mod's own
pack.lua, so the places are the ones the game drives to. The map round each place comes from Overture Maps (the data
BeamNG.Earth builds its world from: roads, parking lots, buildings, water, land cover, places) and the ground from
AWS's open elevation tiles, both cached (--cache). Not quite the game's world:
  - parking lots: the game sees a lot only as the stalls BeamNG.Earth lays out in it for parked cars; here the stalls
    are laid out from the lot's outline the same way (rows along its long side) and the generator is given only them;
  - trees: the tops of the same canopy height model BeamNG.Earth uses (Meta / WRI CHMv2), found the same way, so
    close to the game's but not the same items;
  - road widths: the game's road map has each road's own width; here a width by road class.
The page and the cache hold organisers' places: keep them out of git (the default paths are outside the repo).
"""
import argparse
import hashlib
import html
import io
import json
import math
import os
import re
import struct
import sys
import time
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LUA = ROOT / 'mod' / 'earth_rally' / 'lua' / 'ge' / 'extensions'
TESTS = ROOT / 'tests'
RELEASE = '2026-11-18.0'
BUCKET = 'overturemaps-us-west-2'
REACH_M = 420              # map data this far round each point (the generator's 300 m, plus a park's size)
VIEW_M = 360               # the overview's half width
ZOOM_M = 70                # the park's close-up half width
EARTH_R = 6378137.0
# half a carriageway by road class (the game's road map has each road's own)
HALF_M = {'motorway': 7.0, 'trunk': 6.0, 'primary': 5.0, 'secondary': 4.5, 'tertiary': 4.0, 'residential': 3.5,
          'unclassified': 3.0, 'living_street': 3.0, 'service': 2.5, 'track': 2.0, 'unknown': 3.0}
LOT_SPOT_W, LOT_SPOT_D, LOT_AISLE = 2.5, 5.0, 6.5


# ---------------------------------------------------------------------------------------------- the pack's stops

def lua_runtime():
    import lupa.luajit21 as lj
    lua = lj.LuaRuntime(unpack_returned_tuples=True)
    lua.globals().TESTS = TESTS.as_posix()
    lua.execute(f"package.path = '{LUA.as_posix()}/?.lua;' .. package.path")
    lua.execute("T = dofile(TESTS .. '/testlib.lua'); function log() end; jsonDecode = T.jsonDecode")
    return lua


def pack_results(path):
    """{event file name: its results (results/<same name>.json)}, where the pack has them."""
    out = {}
    if not path:
        return out
    p = Path(path)
    if p.is_dir():
        for f in sorted((p / 'results').glob('*.json')):
            out[f.name] = json.loads(f.read_text(encoding='utf-8'))
    elif zipfile.is_zipfile(p):
        with zipfile.ZipFile(p) as z:
            for n in z.namelist():
                if '/results/' in n.replace('\\', '/') and n.endswith('.json'):
                    out[n.split('/')[-1]] = json.loads(z.read(n).decode('utf-8'))
    return out


def field_after(results, after):
    """The rally's field after its `after`-th stage: the cars with a time on the next one (its leaderboard)."""
    if not results:
        return None
    stages = results.get('stages') or []
    for st in stages[after:]:
        n = sum(1 for t in (st.get('times') or []) if isinstance(t, dict) and isinstance(t.get('seconds'), (int, float)))
        if n:
            return n
    return None


def pack_events(path):
    """[(file name, text)] of the pack's event files: a folder (its events/), or a zip (any events/*.json in it)."""
    p = Path(path)
    out = []
    if p.is_dir():
        for f in sorted((p / 'events').glob('*.json')):
            out.append((f.name, f.read_text(encoding='utf-8')))
    elif zipfile.is_zipfile(p):
        with zipfile.ZipFile(p) as z:
            for n in sorted(z.namelist()):
                if '/events/' in n.replace('\\', '/') and n.endswith('.json'):
                    out.append((n.split('/')[-1], z.read(n).decode('utf-8')))
    if not out:
        sys.exit(f'no events/*.json in {path}')
    return out


def pack_kml(path, event_name):
    """The text of the rally's KML (its stages' lines and controls), beside events/ in the pack, or None."""
    want = event_name.rsplit('.', 1)[0] + '.kml'
    p = Path(path)
    if p.is_dir():
        f = p / want
        return f.read_text(encoding='utf-8') if f.exists() else None
    if zipfile.is_zipfile(p):
        with zipfile.ZipFile(p) as z:
            for n in z.namelist():
                if n.replace('\\', '/').split('/')[-1] == want and '/events/' not in n:
                    return z.read(n).decode('utf-8')
    return None


def kml_points(text):
    """{name: (lat, lon)} of the KML's points (its controls: 'ATC - Low Gap', 'Stop - Low Gap', ...)."""
    out = {}
    for pm in re.findall(r'<Placemark>.*?</Placemark>', text or '', re.S):
        n = re.search(r'<name>(.*?)</name>', pm, re.S)
        c = re.search(r'<Point>.*?<coordinates>\s*([-\d.]+),([-\d.]+)', pm, re.S)
        if n and c:
            out[html.unescape(n.group(1).strip())] = (float(c.group(2)), float(c.group(1)))
    return out


def stage_ends(event, kml):
    """{stage number: (its start (lat, lon) or None, its stop or None)} from the itinerary's SS rows and the KML."""
    pts = kml_points(kml)
    out = {}
    for r in event.get('itinerary') or []:
        if r.get('type') != 'SS' or not r.get('stage'):
            continue
        m = re.match(r'SS\s*(\d+)', str(r.get('control') or ''))
        if not m:
            continue
        st = r['stage']
        start = pts.get(f'ATC - {st}') or pts.get(f'Start - {st}')
        stop = pts.get(f'Stop - {st}') or pts.get(f'FF - {st}')
        out.setdefault(int(m.group(1)), (start, stop))
    return out


def stops_of(lua, events, src=None):
    """Each place the pack's rallies stop at: {key, lat, lon, name, uses: ['01 SnoDrift: Service A', ...],
    used: [(rally, label, the place's type)], near: [{type, lat, lon, name}] (the rally's places round it)}."""
    pack = lua.eval("require('earthRally/pack')")
    f = lua.eval("""function(pack, txt)
      local ev = jsonDecode(txt)
      local ids = setmetatable({}, { __index = function() return 'x' end })   -- (every stage kept)
      local ok, _, stops, start = pcall(pack._itineraryOf, ev, {}, ids, function() end)
      if not ok then return nil end
      local out = {}
      local function one(s)
        if s and s.place and s.place.lat then
          out[#out + 1] = { s.label or s.kind or 'Stop', s.place.name or s.name or '', s.place.lat, s.place.lon,
                            s.place.type or '', s.after or 0 }
        end
      end
      if type(start) == 'table' then one({ label = 'Start', place = start.place or start, after = 0 }) end
      for _, s in ipairs(stops or {}) do one(s) end
      return out
    end""")
    places = {}
    results = pack_results(src)
    for fname, txt in events:
        rows = f(pack, txt)
        if rows is None:
            print(f'  {fname}: not read', file=sys.stderr)
            continue
        rally = fname.rsplit('.', 1)[0].replace(' 2026', '')
        ends = stage_ends(json.loads(txt), pack_kml(src, fname)) if src else {}
        locs = [l for l in (json.loads(txt).get('locations') or [])
                if isinstance(l, dict) and isinstance(l.get('lat'), (int, float)) and isinstance(l.get('lon'), (int, float))]
        for i in range(1, len(rows) + 1):
            label, name, lat, lon = rows[i][1], rows[i][2], float(rows[i][3]), float(rows[i][4])
            typ = rows[i][5] or None
            after = int(rows[i][6] or 0)
            key = f'{lat:.4f},{lon:.4f}'
            pl = places.setdefault(key, {'key': key, 'lat': lat, 'lon': lon, 'name': name, 'uses': [], 'used': [],
                                         'near': []})
            use = f'{rally}: {label}'
            if use not in pl['uses']:
                pl['uses'].append(use)
                pl['used'].append((rally, label, typ))
                pl.setdefault('field', {})[use] = field_after(results.get(fname), after)
                # (where the cars come from: the stage before's stop; where they go: the stage after's start)
                prev = (ends.get(after) or (None, None))[1]
                nxt = (ends.get(after + 1) or (None, None))[0]
                pl.setdefault('ways', {})[use] = (prev, nxt)
            for l in locs:
                d = dist_m(lat, lon, l['lat'], l['lon'])
                if d <= HINT_M and not any(n['lat'] == l['lat'] and n['lon'] == l['lon'] and n['type'] == l.get('type')
                                           for n in pl['near']):
                    pl['near'].append({'type': l.get('type'), 'lat': l['lat'], 'lon': l['lon'], 'd': d,
                                       'name': l.get('name') or '', 'geocoded': geocoded(l)})
                if d <= 3:
                    pl['geocoded'] = pl.get('geocoded', True) and geocoded(l)
    return list(places.values())


GEOCODED_W = 0.3            # (servicePark.GEOCODED_W)
HINT_M = 400                # the rally's other places this near a stop are its site (its controls, check-in, refuel)
HINT_TYPES = {'service': {'service', 'remote_service', 'flexi_service', 'regroup', 'refuel', 'registration', 'other'},
              'parc': {'parc_expose', 'parc_ferme', 'ceremonial_start', 'podium', 'other'}}


def geocoded(loc):
    """A place found only from its street address (a guess at the spot), not the route book's GPS."""
    return 'geocoded' in str(loc.get('coord_source') or '').lower()


def dist_m(lat0, lon0, lat1, lon1):
    k = math.pi / 180 * EARTH_R
    return math.hypot((lon1 - lon0) * k * math.cos(math.radians(lat0)), (lat1 - lat0) * k)


def purposes(lua, sp, place):
    """{purpose: [use, ...]}: each use of the place a service park or a parc expose, by the generator's rule."""
    out = {}
    for (rally, label, typ), use in zip(place['used'], place['uses']):
        near = [{'type': n['type'], 'd': n['d']} for n in place['near'] if n['d'] > 3]
        pur = sp.purposeOf(typ, to_lua(lua, near))
        out.setdefault(pur, []).append(use)
    return out


def field_of(place, uses):
    """The most cars any of these uses has (its rally's leaderboard there), or None."""
    ns = [place.get('field', {}).get(u) for u in uses]
    ns = [n for n in ns if n]
    return max(ns) if ns else None


def ways_of(place, uses):
    """Where these uses' cars come from and go to, in metres from the point: ([(x, y)...], [(x, y)...])."""
    xy = frame(place['lat'], place['lon'])
    from_, to = [], []
    for u in uses:
        prev, nxt = place.get('ways', {}).get(u, (None, None))
        for pt, out in ((prev, from_), (nxt, to)):
            if pt:
                q = xy(pt[1], pt[0])
                if q not in out:
                    out.append(q)
    return from_, to


def hints_of(place, purpose):
    """The rally's own places round the stop, for the generator: [x, y, weight]."""
    xy = frame(place['lat'], place['lon'])
    return [list(xy(n['lon'], n['lat'])) + [GEOCODED_W if n['geocoded'] else 1.0] for n in place['near']
            if n['type'] in HINT_TYPES[purpose] and n['d'] > 3]


# ---------------------------------------------------------------------------------------------- the map round a place

def frame(lat0, lon0):
    k = math.cos(math.radians(lat0))
    def xy(lon, lat):
        return ((lon - lon0) * math.pi / 180 * EARTH_R * k, (lat - lat0) * math.pi / 180 * EARTH_R)
    return xy


def wkb(buf):
    """Geometries of a WKB blob as ('Point', (x, y)) / ('LineString', [...]) / ('Polygon', [rings]) lists."""
    out = []

    def read(o):
        bo = '<' if buf[o] == 1 else '>'
        t = struct.unpack_from(bo + 'I', buf, o + 1)[0] % 1000
        o += 5
        if t == 1:
            x, y = struct.unpack_from(bo + 'dd', buf, o)
            return o + 16, [('Point', (x, y))]
        if t == 2:
            n = struct.unpack_from(bo + 'I', buf, o)[0]
            o += 4
            pts = [struct.unpack_from(bo + 'dd', buf, o + 16 * i) for i in range(n)]
            return o + 16 * n, [('LineString', pts)]
        if t == 3:
            nr = struct.unpack_from(bo + 'I', buf, o)[0]
            o += 4
            rings = []
            for _ in range(nr):
                n = struct.unpack_from(bo + 'I', buf, o)[0]
                o += 4
                rings.append([struct.unpack_from(bo + 'dd', buf, o + 16 * i) for i in range(n)])
                o += 16 * n
            return o, [('Polygon', rings)]
        if t in (4, 5, 6, 7):
            n = struct.unpack_from(bo + 'I', buf, o)[0]
            o += 4
            got = []
            for _ in range(n):
                o, g = read(o)
                got += g
            return o, got
        raise ValueError(f'WKB type {t}')
    _, out = read(0)
    return out


def overture_fs():
    import pyarrow.fs as pf
    kw = dict(anonymous=True, region='us-west-2')
    proxy = os.environ.get('HTTPS_PROXY') or os.environ.get('https_proxy')
    if proxy:
        kw['proxy_options'] = proxy
    ca = os.environ.get('AWS_CA_BUNDLE') or os.environ.get('SSL_CERT_FILE')
    if ca:
        kw['tls_ca_file_path'] = ca
    return pf.S3FileSystem(**kw)


def overture(fs, theme, typ, box, columns, where=None):
    import pyarrow.compute as pc
    import pyarrow.dataset as ds
    d = ds.dataset(f'{BUCKET}/release/{RELEASE}/theme={theme}/type={typ}/', filesystem=fs, format='parquet')
    x0, y0, x1, y1 = box
    f = ((pc.field('bbox', 'xmax') >= x0) & (pc.field('bbox', 'xmin') <= x1)
         & (pc.field('bbox', 'ymax') >= y0) & (pc.field('bbox', 'ymin') <= y1))
    if where is not None:
        f = f & where
    return d.to_table(filter=f, columns=columns).to_pylist()


def fetch_map(fs, lat, lon):
    import pyarrow.compute as pc
    dlat = REACH_M / (math.pi / 180 * EARTH_R)
    dlon = dlat / math.cos(math.radians(lat))
    box = (lon - dlon, lat - dlat, lon + dlon, lat + dlat)
    t0 = time.time()
    m = {}
    m['roads'] = [{'class': r['class'], 'subclass': r['subclass'], 'geometry': r['geometry']}
                  for r in overture(fs, 'transportation', 'segment', box, ['class', 'subclass', 'geometry'],
                                    pc.field('subtype') == 'road')]
    m['infra'] = [{'class': r['class'], 'geometry': r['geometry']}
                  for r in overture(fs, 'base', 'infrastructure', box, ['class', 'geometry'],
                                    pc.field('class').isin(['parking', 'parking_space']))]
    m['buildings'] = [{'geometry': r['geometry']} for r in overture(fs, 'buildings', 'building', box, ['geometry'])]
    m['water'] = [{'geometry': r['geometry']} for r in overture(fs, 'base', 'water', box, ['geometry'])]
    m['land_use'] = [{'subtype': r['subtype'], 'class': r['class'], 'geometry': r['geometry']}
                     for r in overture(fs, 'base', 'land_use', box, ['subtype', 'class', 'geometry'])]
    m['land_cover'] = [{'subtype': r['subtype'], 'geometry': r['geometry']}
                       for r in overture(fs, 'base', 'land_cover', box, ['subtype', 'geometry'],
                                         pc.field('subtype').isin(['forest', 'mangrove']))]
    m['land'] = [{'class': r['class'], 'geometry': r['geometry']}
                 for r in overture(fs, 'base', 'land', box, ['class', 'geometry'],
                                   pc.field('class').isin(['tree', 'wood', 'forest']))]
    m['places'] = [{'name': (r['names'] or {}).get('primary'), 'category': r['basic_category'],
                    'geometry': r['geometry']}
                   for r in overture(fs, 'places', 'place', box, ['names', 'basic_category', 'geometry'])]
    print(f'    map data in {time.time() - t0:.0f} s', file=sys.stderr)
    return m


def terrarium(z, x, y, cache):
    f = cache / 'dem' / f'{z}_{x}_{y}.png'
    if not f.exists():
        f.parent.mkdir(parents=True, exist_ok=True)
        url = f'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png'
        with urllib.request.urlopen(url, timeout=60) as r:
            f.write_bytes(r.read())
    from PIL import Image
    im = Image.open(f).convert('RGB')
    return im.load(), im.size[0]


def ground_fn(lat0, lon0, cache):
    """z(x, y) in metres from the open elevation tiles (zoom 15, ~4 m a pixel here), bilinear."""
    z = 15
    n = 2 ** z
    k = math.cos(math.radians(lat0))
    tiles = {}

    def px(lat, lon):
        fx = (lon + 180) / 360 * n * 256
        fy = (1 - math.log(math.tan(math.radians(lat)) + 1 / math.cos(math.radians(lat))) / math.pi) / 2 * n * 256
        return fx, fy

    def h(ix, iy):
        tx, ty = ix // 256, iy // 256
        t = tiles.get((tx, ty))
        if t is None:
            try:
                t = terrarium(z, tx, ty, cache)
            except Exception as e:      # (no ground: the generator skips the flatness check)
                print(f'    no elevation tile {tx},{ty}: {e}', file=sys.stderr)
                t = False
            tiles[(tx, ty)] = t
        if not t:
            return None
        r, g, b = t[0][ix % 256, iy % 256]
        return r * 256 + g + b / 256 - 32768

    def fn(x, y):
        lat = lat0 + y / (math.pi / 180 * EARTH_R)
        lon = lon0 + x / (math.pi / 180 * EARTH_R * k)
        fx, fy = px(lat, lon)
        ix, iy = int(math.floor(fx - 0.5)), int(math.floor(fy - 0.5))
        ax, ay = fx - 0.5 - ix, fy - 0.5 - iy
        vals = [h(ix, iy), h(ix + 1, iy), h(ix, iy + 1), h(ix + 1, iy + 1)]
        if any(v is None for v in vals):
            return None
        return (vals[0] * (1 - ax) * (1 - ay) + vals[1] * ax * (1 - ay) + vals[2] * (1 - ax) * ay + vals[3] * ax * ay)
    return fn


def load_map(place, cache, fs_holder):
    f = cache / 'overture' / f'{RELEASE}_{place["key"].replace(",", "_")}_{REACH_M}.json'
    if f.exists():
        return json.loads(f.read_text())
    if fs_holder[0] is None:
        fs_holder[0] = overture_fs()
    raw = fetch_map(fs_holder[0], place['lat'], place['lon'])
    # (the geometry as plain lists, so the cache is JSON)
    for rows in raw.values():
        for r in rows:
            r['geometry'] = [[g[0], g[1]] for g in wkb(r['geometry'])]
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text(json.dumps(raw))
    return raw


# ---------------------------------------------------------------------------------------------- trees (canopy)

CHM_URL = ('https://dataforgood-fb-data.s3.amazonaws.com/forests/v2/global/dinov3_global_chm_v2_ml3/chm/{q}.tif')
CHM_PX = 2 * math.pi * EARTH_R / (256 * 2 ** 17)     # 1.194 m: the z17 Web-Mercator pixel (32768 a z10 file)
TREE_MIN_M = 3.0             # BeamNG.Earth's (server/vegetation.py): canopy tops this tall are trees
CROWN_SPACING = 0.5


def _get(url, start, end):
    req = urllib.request.Request(url, headers={'Range': f'bytes={start}-{end - 1}'})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()


class Cog:
    """Just enough of a Cloud-Optimised GeoTIFF for the canopy files: tiled, one band, uint8, Deflate, predictor 1/2."""
    def __init__(self, url):
        self.url = url
        h = _get(url, 0, 65536)
        bo = '<' if h[:2] == b'II' else '>'
        big = struct.unpack_from(bo + 'H', h, 2)[0] == 43
        off = struct.unpack_from(bo + ('Q' if big else 'I'), h, 8 if big else 4)[0]
        n = struct.unpack_from(bo + ('Q' if big else 'H'), h, off)[0]
        o = off + (8 if big else 2)
        size = {1: 1, 3: 2, 4: 4, 16: 8}
        fmt = {1: 'B', 3: 'H', 4: 'I', 16: 'Q'}
        tags = {}
        for i in range(n):
            e = o + i * (20 if big else 12)
            tag, typ = struct.unpack_from(bo + 'HH', h, e)
            cnt = struct.unpack_from(bo + ('Q' if big else 'I'), h, e + 4)[0]
            if typ not in size:
                continue
            nb = size[typ] * cnt
            vo = e + (12 if big else 8)
            if nb > (8 if big else 4):
                vo = struct.unpack_from(bo + ('Q' if big else 'I'), h, vo)[0]
                data = h[vo:vo + nb] if vo + nb <= len(h) else _get(url, vo, vo + nb)
            else:
                data = h[vo:vo + nb]
            tags[tag] = struct.unpack(bo + fmt[typ] * cnt, data)
        self.w, self.tw, self.th = tags[256][0], tags[322][0], tags[323][0]
        self.offs, self.counts = tags[324], tags[325]
        self.pred = tags.get(317, (1,))[0]
        self.across = (self.w + self.tw - 1) // self.tw

    def tile(self, tx, ty):
        import zlib
        import numpy as np
        i = ty * self.across + tx
        if not self.counts[i]:
            return np.zeros((self.th, self.tw), np.uint8)
        a = np.frombuffer(zlib.decompress(_get(self.url, self.offs[i], self.offs[i] + self.counts[i])), np.uint8)
        a = a[:self.tw * self.th].reshape(self.th, self.tw).copy()
        if self.pred == 2:
            a = np.cumsum(a, axis=1, dtype=np.uint8)
        return a


def merc_px(lat, lon):
    n = 256 * 2 ** 17
    x = (lon + 180) / 360 * n
    y = (1 - math.log(math.tan(math.radians(lat)) + 1 / math.cos(math.radians(lat))) / math.pi) / 2 * n
    return x, y


def quadkey(x, y, z):
    q = ''
    for i in range(z, 0, -1):
        m = 1 << (i - 1)
        q += str((1 if x & m else 0) + (2 if y & m else 0))
    return q


def canopy_trees(lat0, lon0, cache):
    """Tree tops round the point as BeamNG.Earth finds them: local tops of the canopy height model taller than
    TREE_MIN_M, kept CROWN_SPACING crowns apart (crown 0.12 h + 1 m across). [[x, y], ...] in metres, or None."""
    import numpy as np
    f = cache / 'canopy' / f'{lat0:.4f}_{lon0:.4f}_{REACH_M}.npy'
    k = math.cos(math.radians(lat0))
    cx, cy = merc_px(lat0, lon0)
    rp = int(REACH_M / (CHM_PX * k)) + 2          # (a Mercator pixel is CHM_PX * cos(lat) on the ground)
    x0, y0 = int(cx) - rp, int(cy) - rp
    if f.exists():
        h = np.load(f)
    else:
        h = np.zeros((2 * rp, 2 * rp), np.uint8)
        cogs = {}
        try:
            for ty in range(y0 // 512, (y0 + 2 * rp) // 512 + 1):
                for tx in range(x0 // 512, (x0 + 2 * rp) // 512 + 1):
                    fx, fy = tx * 512 // 32768, ty * 512 // 32768
                    q = quadkey(fx, fy, 10)
                    if q not in cogs:
                        cogs[q] = Cog(CHM_URL.format(q=q))
                    t = cogs[q].tile(tx - fx * 64, ty - fy * 64)
                    gx, gy = tx * 512 - x0, ty * 512 - y0
                    sx0, sy0 = max(0, -gx), max(0, -gy)
                    sx1, sy1 = min(512, 2 * rp - gx), min(512, 2 * rp - gy)
                    if sx1 > sx0 and sy1 > sy0:
                        h[gy + sy0:gy + sy1, gx + sx0:gx + sx1] = t[sy0:sy1, sx0:sx1]
        except Exception as e:
            print(f'    no canopy data: {e}', file=sys.stderr)
            return None
        f.parent.mkdir(parents=True, exist_ok=True)
        np.save(f, h)
    hf = np.where(h == 255, 0, h).astype(np.float32)
    # lightly smoothed (3 x 3), then the tallest first, each kept unless a kept top is within its spacing
    p = np.pad(hf, 1, mode='edge')
    sm = sum(p[1 + dy:1 + dy + hf.shape[0], 1 + dx:1 + dx + hf.shape[1]] for dy in (-1, 0, 1) for dx in (-1, 0, 1)) / 9
    mx = np.maximum.reduce([np.pad(sm, 1, mode='edge')[1 + dy:1 + dy + sm.shape[0], 1 + dx:1 + dx + sm.shape[1]]
                            for dy in (-1, 0, 1) for dx in (-1, 0, 1)])
    ys, xs = np.nonzero((sm >= TREE_MIN_M) & (sm >= mx))
    order = np.argsort(-sm[ys, xs], kind='stable')
    px_m = CHM_PX * k
    kept, cells = [], {}
    for i in order:
        x = (xs[i] + x0 + 0.5 - cx) * px_m
        y = -(ys[i] + y0 + 0.5 - cy) * px_m
        r = CROWN_SPACING * (0.12 * sm[ys[i], xs[i]] + 1.0)
        gx, gy = int(x // 4), int(y // 4)
        ok = True
        for ddx in (-1, 0, 1):
            for ddy in (-1, 0, 1):
                for (ox, oy) in cells.get((gx + ddx, gy + ddy), ()):
                    if (ox - x) ** 2 + (oy - y) ** 2 < r * r:
                        ok = False
                        break
                if not ok:
                    break
            if not ok:
                break
        if ok:
            kept.append([float(x), float(y)])
            cells.setdefault((gx, gy), []).append((x, y))
    return kept


# ---------------------------------------------------------------------------------------------- the world it is given

def _h01(*parts):
    return int(hashlib.md5('|'.join(map(str, parts)).encode()).hexdigest()[:8], 16) / 0xFFFFFFFF


def in_poly(poly, x, y):
    c = False
    j = len(poly) - 1
    for i in range(len(poly)):
        xi, yi = poly[i]
        xj, yj = poly[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi:
            c = not c
        j = i
    return c


def min_rect(pts):
    """Smallest rectangle round points: centre, unit long axis u, half length, half width."""
    best = None
    n = len(pts)
    for i in range(n):
        (ax, ay), (bx, by) = pts[i], pts[(i + 1) % n]
        l = math.hypot(bx - ax, by - ay)
        if l < 1e-6:
            continue
        ux, uy = (bx - ax) / l, (by - ay) / l
        s = [p[0] * ux + p[1] * uy for p in pts]
        t = [-p[0] * uy + p[1] * ux for p in pts]
        area = (max(s) - min(s)) * (max(t) - min(t))
        if best is None or area < best[0]:
            ca, cb = (max(s) + min(s)) / 2, (max(t) + min(t)) / 2
            best = (area, ca * ux - cb * uy, ca * uy + cb * ux, ux, uy, (max(s) - min(s)) / 2, (max(t) - min(t)) / 2)
    if best is None:
        return None
    _, cx, cy, ux, uy, hl, hw = best
    if hw > hl:
        ux, uy, hl, hw = -uy, ux, hw, hl
    return cx, cy, ux, uy, hl, hw


def lot_stalls(ring, blockers):
    """A lot's stalls as BeamNG.Earth lays them out (server/parking.py lot_spots): rows along the lot's long side,
    nose to nose across aisles, each stall wholly inside the lot and not in a building."""
    r = min_rect(ring)
    if not r:
        return []
    cx, cy, ux, uy, hl, hw = r
    vx, vy = -uy, ux
    out = []
    n_along = int((2 * hl - 2 * 1.0) // LOT_SPOT_W)
    if n_along < 1 or hw < LOT_SPOT_D / 2:
        return []
    # rows: a pair of rows nose to nose, then an aisle, across the width
    offs, off = [], LOT_SPOT_D / 2
    while off + LOT_SPOT_D / 2 <= 2 * hw + 1e-6:
        offs.append((off, -1))
        if off + LOT_SPOT_D * 1.5 <= 2 * hw:
            offs.append((off + LOT_SPOT_D, 1))
        off += 2 * LOT_SPOT_D + LOT_AISLE
    for off, nose in offs:
        for i in range(n_along):
            a = (i - (n_along - 1) / 2) * LOT_SPOT_W
            b = off - hw
            x, y = cx + ux * a + vx * b, cy + uy * a + vy * b
            corners = [(x + ux * sa * (LOT_SPOT_W / 2 - .1) + vx * sb * (LOT_SPOT_D / 2 - .1),
                        y + uy * sa * (LOT_SPOT_W / 2 - .1) + vy * sb * (LOT_SPOT_D / 2 - .1))
                       for sa, sb in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
            if not all(in_poly(ring, px, py) for px, py in corners):
                continue
            if any(in_poly(b2, x, y) for b2 in blockers):
                continue
            out.append({'x': x, 'y': y, 'heading': math.degrees(math.atan2(nose * vy, nose * vx)) % 360})
    return out


def off_roads(trees, roads, buildings):
    """The tops not on a road (its half width + 1 m; footpaths kept) nor in a building: BeamNG.Earth leaves those out."""
    cell = 20.0
    segs = {}
    for r in roads:
        if r['class'] in ('footway', 'path', 'cycleway', 'pedestrian', 'steps', 'bridleway'):
            continue
        pts = r['pts']
        for a, b in zip(pts, pts[1:]):
            for gx in range(int(min(a[0], b[0]) // cell) - 1, int(max(a[0], b[0]) // cell) + 2):
                for gy in range(int(min(a[1], b[1]) // cell) - 1, int(max(a[1], b[1]) // cell) + 2):
                    segs.setdefault((gx, gy), []).append((a, b, r['half'] + 1.0))
    bcell = {}
    for ring in buildings:
        xs, ys = [p[0] for p in ring], [p[1] for p in ring]
        for gx in range(int(min(xs) // cell), int(max(xs) // cell) + 1):
            for gy in range(int(min(ys) // cell), int(max(ys) // cell) + 1):
                bcell.setdefault((gx, gy), []).append(ring)
    out = []
    for x, y in trees:
        key = (int(x // cell), int(y // cell))
        hit = False
        for a, b, hw in segs.get(key, ()):
            dx, dy = b[0] - a[0], b[1] - a[1]
            l2 = dx * dx + dy * dy
            t = max(0.0, min(1.0, ((x - a[0]) * dx + (y - a[1]) * dy) / l2)) if l2 > 0 else 0.0
            if (a[0] + dx * t - x) ** 2 + (a[1] + dy * t - y) ** 2 < hw * hw:
                hit = True
                break
        if not hit and any(in_poly(ring, x, y) for ring in bcell.get(key, ())):
            hit = True
        if not hit:
            out.append([x, y])
    return out


def world_of(place, raw, trees=None):
    xy = frame(place['lat'], place['lon'])
    w = {'roads': [], 'stalls': [], 'lots': [], 'buildings': [], 'trees': [], 'water': [], 'parks': [], 'hints': [],
         'land_use': [], 'forest': []}

    def rings(geoms):
        for kind, g in geoms:
            if kind == 'Polygon' and g and len(g[0]) >= 4:
                yield [list(xy(*p)) for p in g[0][:-1]]

    for r in raw['roads']:
        for kind, g in r['geometry']:
            if kind == 'LineString' and len(g) >= 2:
                w['roads'].append({'pts': [list(xy(*p)) for p in g], 'class': r['class'] or 'unknown',
                                   'subclass': r['subclass'], 'half': HALF_M.get(r['class'] or 'unknown', 3.0)})
    for b in raw['buildings']:
        w['buildings'] += list(rings(b['geometry']))
    for b in raw['water']:
        w['water'] += list(rings(b['geometry']))
    for r in raw['infra']:
        if r['class'] == 'parking':
            for ring in rings(r['geometry']):
                w['lots'].append(ring)
                w['stalls'] += lot_stalls(ring, w['buildings'])
    for r in raw['land_use']:
        for ring in rings(r['geometry']):
            w['land_use'].append({'class': r['class'], 'subtype': r['subtype'], 'ring': ring})
    # trees: the canopy model's tops (as the game); without it, mapped single trees and forest filled every ~7 m
    for r in raw['land']:
        for kind, g in r['geometry']:
            if kind == 'Polygon':
                w['forest'] += list(rings([(kind, g)]))
    for r in raw['land_cover']:
        w['forest'] += list(rings(r['geometry']))
    if trees is not None:
        w['trees'] = off_roads(trees, w['roads'], w['buildings'])
    else:
        for r in raw['land']:
            for kind, g in r['geometry']:
                if kind == 'Point':
                    w['trees'].append(list(xy(*g)))
        for ring in w['forest']:
            xs, ys = [p[0] for p in ring], [p[1] for p in ring]
            x0, x1 = max(min(xs), -REACH_M), min(max(xs), REACH_M)
            y0, y1 = max(min(ys), -REACH_M), min(max(ys), REACH_M)
            x = x0
            while x <= x1:
                y = y0
                while y <= y1:
                    jx = x + (_h01(x, y, 'x') - .5) * 5
                    jy = y + (_h01(x, y, 'y') - .5) * 5
                    if in_poly(ring, jx, jy):
                        w['trees'].append([jx, jy])
                    y += 7
                x += 7
    for p in raw['places']:
        cat = (p['category'] or '')
        if 'park' in cat and 'parking' not in cat:
            for kind, g in p['geometry']:
                if kind == 'Point':
                    w['parks'].append(list(xy(*g)))
    return w


# ---------------------------------------------------------------------------------------------- the generator

def to_lua(lua, v):
    if isinstance(v, dict):
        return lua.table_from({k: to_lua(lua, x) for k, x in v.items()})
    if isinstance(v, (list, tuple)):
        return lua.table_from([to_lua(lua, x) for x in v])
    return v


def from_lua(v, depth=0):
    if depth > 8:
        return None
    if type(v).__name__ == '_LuaTable':
        keys = list(v.keys())
        if keys and all(isinstance(k, int) for k in keys):
            return [from_lua(v[k], depth + 1) for k in sorted(keys)]
        out = {}
        for k in keys:
            if k in ('road', 'lot') and depth > 0:      # (back references: the road's own table)
                out[k] = {'class': v[k]['class']} if k == 'road' else from_lua(v[k], depth + 1)
                continue
            if k in ('slots', 'entrances', 'entIn', 'entOut') and type(v[k]).__name__ == '_LuaTable':
                if k in ('entIn', 'entOut'):
                    out[k] = {'x': v[k]['x'], 'y': v[k]['y']}
                elif k == 'entrances':
                    out[k] = [{'x': e['x'], 'y': e['y']} for e in v[k].values()]
                continue
            out[k] = from_lua(v[k], depth + 1)
        return out
    return v


# the roads the game's road map has: BeamNG.Earth leaves these out of it (server/navgraph.py SKIP_SUBCLASSES)
SKIP_SUBCLASSES = {'driveway', 'parking_aisle', 'sidewalk', 'crosswalk', 'cycle_crossing'}
FOOT = {'footway', 'path', 'cycleway', 'pedestrian', 'steps', 'bridleway'}


def run(lua, sp, world, ground, purpose='service', hints=(), point_w=1.0, cars=None, from_=(), to=()):
    given = dict(world)
    given['roads'] = [r for r in world['roads'] if r['subclass'] not in SKIP_SUBCLASSES and r['class'] not in FOOT]
    # (the lots' outlines and their driveways: the game has neither yet, only the stalls; BeamNG.Earth's server has
    # both, so the game can be given them)
    given['access'] = [r for r in world['roads'] if r['class'] not in FOOT]
    given['hints'] = list(hints)
    given['pointW'] = point_w
    w = to_lua(lua, {k: given[k] for k in ('roads', 'access', 'stalls', 'lots', 'buildings', 'trees', 'water', 'parks',
                                            'hints', 'pointW')})
    w['ground'] = ground
    t0 = time.time()
    opts = {'purpose': purpose}
    if cars:
        opts['cars'] = cars
    if from_:
        opts['from'] = [list(p) for p in from_]
    if to:
        opts['to'] = [list(p) for p in to]
    best, cands = sp.generate(w, to_lua(lua, opts))
    dt = time.time() - t0
    return from_lua(best) if best else None, from_lua(cands) or [], dt


# ---------------------------------------------------------------------------------------------- the page

PURPOSE = {'service': 'service park', 'parc': 'parc exposé'}


def away(b):
    """How far the park is from the point: its nearest edge (0 when the point is in it)."""
    if not b:
        return ''
    if b.get('whole') and b.get('poly'):
        if in_poly(b['poly'], 0, 0):
            return 'at'
        ring = b['poly']
        d = min(seg_dist(0, 0, ring[i - 1], ring[i]) for i in range(len(ring)))
        return f'{d:.0f} m'
    return f'{math.hypot(b["rect"]["cx"], b["rect"]["cy"]):.0f} m'


def route_note(lay):
    rt = lay.get('route')
    if not rt:
        return ''
    off = f', {rt["offroad"]:.0f} m of it off the paving' if rt.get('offroad', 0) >= 3 else ''
    return f', a {rt["len"]:.0f} m way through{off}'


COMPASS = ['east', 'north-east', 'north', 'north-west', 'west', 'south-west', 'south', 'south-east']


def compass(p):
    return COMPASS[round(math.degrees(math.atan2(p[1], p[0])) / 45) % 8]


def ways_note(r, b):
    """Which way the cars come in and go out, by road."""
    if b.get('gatesMissed'):
        n = int(b['gatesMissed'])
        return (f'<span class="none">{"One way" if n == 1 else f"{n} ways"} by road to or from the stages either side '
                'only by driving through it</span> (the cars turn round); the rest drawn.')
    fr, to = r.get('from') or [], r.get('to') or []
    parts = []
    if fr:
        parts.append('in from the ' + ' and '.join(sorted({compass(p) for p in fr})) + ' (green)')
    if to:
        parts.append('out to the ' + ' and '.join(sorted({compass(p) for p in to})) + ' (blue)')
    if not parts:
        return 'Its controls lead out of the map by road.'
    return 'By road ' + ', '.join(parts) + (', turned round for that' if b.get('turned') else '') + '.'


def seg_dist(x, y, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    l2 = dx * dx + dy * dy
    t = max(0, min(1, ((x - a[0]) * dx + (y - a[1]) * dy) / l2)) if l2 else 0
    return math.hypot(a[0] + dx * t - x, a[1] + dy * t - y)


KIND_NAME = {'area': "the organiser's area", 'lot': 'a parking lot', 'yard': 'open ground', 'street': 'the street'}


def corners(r):
    out = []
    for sa, sb in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
        a, b = sa * r['hl'], sb * r['hw']
        out.append((r['cx'] + r['ux'] * a - r['uy'] * b, r['cy'] + r['uy'] * a + r['ux'] * b))
    return out


def svg(world, best, cands, cx, cy, half, px, zoom, hints=()):
    s = px / (2 * half)

    def P(x, y):
        return (x - cx + half) * s, (half - (y - cy)) * s

    def poly(pts, **a):
        d = ' '.join(f'{X:.1f},{Y:.1f}' for X, Y in (P(*p) for p in pts))
        at = ' '.join(f'{k.replace("_", "-")}="{v}"' for k, v in a.items())
        return f'<polygon points="{d}" {at}/>'

    def line(pts, **a):
        d = ' '.join(f'{X:.1f},{Y:.1f}' for X, Y in (P(*p) for p in pts))
        at = ' '.join(f'{k.replace("_", "-")}="{v}"' for k, v in a.items())
        return f'<polyline points="{d}" fill="none" {at}/>'

    def near(pts):
        return any(abs(p[0] - cx) < half * 1.3 and abs(p[1] - cy) < half * 1.3 for p in pts)

    o = [f'<svg viewBox="0 0 {px} {px}" width="{px}" height="{px}" class="map">',
         f'<rect width="{px}" height="{px}" fill="#2b3127"/>']
    for lu in world['land_use']:
        if near(lu['ring']):
            c = {'park': '#35502f', 'recreation': '#35502f', 'education': '#3b3f33', 'agriculture': '#3a3d27'}.get(
                lu['subtype'], '#30362c')
            o.append(poly(lu['ring'], fill=c, stroke='none'))
    for ring in world['forest']:
        if near(ring):
            o.append(poly(ring, fill='#213a21', stroke='none'))
    for ring in world['water']:
        if near(ring):
            o.append(poly(ring, fill='#27445e', stroke='none'))
    for ring in world['lots']:
        if near(ring):
            o.append(poly(ring, fill='#4a4d51', stroke='#8a8d92', stroke_width=1))
    for r in world['roads']:
        if near(r['pts']):
            w = max(1.0, 2 * r['half'] * s)
            col = '#6b6e72' if r['subclass'] in ('parking_aisle', 'driveway') else '#8c8f94'
            if r['class'] in ('footway', 'path', 'cycleway', 'pedestrian', 'steps', 'bridleway'):
                o.append(line(r['pts'], stroke='#7d7766', stroke_width=max(.8, 1.2 * s), stroke_dasharray='3 3'))
            else:
                o.append(line(r['pts'], stroke=col, stroke_width=f'{w:.1f}', stroke_linecap='round'))
    if zoom:
        for st in world['stalls']:
            if abs(st['x'] - cx) < half and abs(st['y'] - cy) < half:
                X, Y = P(st['x'], st['y'])
                o.append(f'<circle cx="{X:.1f}" cy="{Y:.1f}" r="{max(1, .9 * s):.1f}" fill="#9aa0a8" opacity=".5"/>')
    for ring in world['buildings']:
        if near(ring):
            o.append(poly(ring, fill='#7a6e64', stroke='#a89a8c', stroke_width=.6))
    tr = max(1.0, 1.4 * s)
    for t in world['trees']:
        if abs(t[0] - cx) < half and abs(t[1] - cy) < half:
            X, Y = P(*t)
            o.append(f'<circle cx="{X:.1f}" cy="{Y:.1f}" r="{tr:.1f}" fill="#4f8a3f" opacity=".85"/>')
    if not zoom:
        X, Y = P(0, 0)
        o.append(f'<circle cx="{X:.1f}" cy="{Y:.1f}" r="{300 * s:.1f}" fill="none" stroke="#ffffff" '
                 f'stroke-opacity=".25" stroke-dasharray="6 6"/>')
        # the best few that passed, faint
        shown = 0
        for c in cands:
            if c.get('why') is None and c is not best and shown < 12:
                o.append(poly(corners(c['rect']), fill='none', stroke='#f2c21d', stroke_opacity='.45',
                              stroke_width=1))
                shown += 1
    if best:
        r = best['rect']
        o.append(poly(best.get('poly') or corners(r), fill='#f26b1d', fill_opacity='.12', stroke='#f26b1d',
                      stroke_width=2))
        lay = best.get('layout') or {}
        if zoom:
            # a service park's own lanes and pitches: gravel, paving, or marked out on the lot's
            surf = lay.get('surface')
            way_col = {'gravel': '#a08f6c', 'asphalt': '#5a5e64', 'lot': '#62666d'}.get(surf, '#62666d')
            pitch_col = {'gravel': '#7d7158', 'asphalt': '#46494e', 'lot': '#53575d'}.get(surf, '#53575d')
            for p in lay.get('pitches') or []:
                o.append(poly(corners(p), fill=pitch_col, stroke='#2b3127', stroke_width=.6))
            for w in lay.get('ways') or []:
                o.append(line([(w[1], w[2]), (w[3], w[4])], stroke=way_col,
                              stroke_width=f'{max(1.0, 2 * w.get("half", 3) * s):.1f}', stroke_linecap='butt'))
            if lay.get('lane'):
                o.append(line(lay['lane'], stroke='#f26b1d', stroke_width=max(1.5, .8 * s), stroke_dasharray='6 4'))
            for it in lay.get('items') or []:
                X, Y = P(it['x'], it['y'])
                k = it['kind']
                if k == 'tent':
                    dx, dy = it['dx'], it['dy']           # the tent faces (dx, dy): its 6 m side across that
                    hx, hy = -dy * 3, dx * 3
                    fx, fy = dx * 1.5, dy * 1.5
                    pts = [(it['x'] + hx + fx, it['y'] + hy + fy), (it['x'] - hx + fx, it['y'] - hy + fy),
                           (it['x'] - hx - fx, it['y'] - hy - fy), (it['x'] + hx - fx, it['y'] + hy - fy)]
                    o.append(poly(pts, fill='#1f3b73' if it.get('own') else '#5b5f66',
                                  stroke='#9fb4dd' if it.get('own') else '#9aa0a8', stroke_width=1))
                    # (its open side)
                    o.append(line([pts[0], pts[1]], stroke='#f4f6fa', stroke_width=f'{max(1.2, .5 * s):.1f}'))
                elif k == 'car':
                    dx, dy = it['dx'], it['dy']           # the car's nose (dx, dy): 4.4 x 1.9 m
                    hx, hy = -dy * .95, dx * .95
                    fx, fy = dx * 2.2, dy * 2.2
                    pts = [(it['x'] + hx + fx, it['y'] + hy + fy), (it['x'] - hx + fx, it['y'] - hy + fy),
                           (it['x'] - hx - fx, it['y'] - hy - fy), (it['x'] + hx - fx, it['y'] + hy - fy)]
                    if it.get('empty'):            # (your place in the line: you stop in the lane beside it)
                        o.append(poly(pts, fill='none', stroke='#2f6fd6', stroke_width=1.5, stroke_dasharray='3 2'))
                    else:
                        o.append(poly(pts, fill='#2f6fd6' if it.get('own') else '#c9ccd2', stroke='none'))
                elif k == 'bay':
                    pass
                else:
                    col = {'tcIn': '#e5533d', 'tcOut': '#e5533d', 'tcInOut': '#e5533d', 'tcWarnIn': '#ffd36b',
                           'tcWarnOut': '#ffd36b'}[k]
                    q = max(3, 1.0 * s)
                    o.append(f'<rect x="{X - q:.1f}" y="{Y - q:.1f}" width="{2 * q:.1f}" height="{2 * q:.1f}" '
                             f'fill="{col}"/>')
            bay = (lay.get('stops') or {}).get('bay')
            if bay:
                o.append(poly(corners(bay), fill='none', stroke='#f26b1d', stroke_width=1.5, stroke_dasharray='4 3'))
    # the ways by road: in from the stage before (green), out to the one after (blue)
    for w in (best or {}).get('roads') or []:
        o.append(line(w['pts'], stroke='#4fd17a' if w['dir'] == 'in' else '#5aa8ff', stroke_width=3 if zoom else 2.5,
                      stroke_opacity=0.85, stroke_dasharray='6 4' if w['dir'] == 'out' else 'none'))
    for h in hints:
        X, Y = P(h[0], h[1])
        o.append(f'<path d="M{X:.1f} {Y - 6:.1f}L{X + 6:.1f} {Y:.1f}L{X:.1f} {Y + 6:.1f}L{X - 6:.1f} {Y:.1f}Z" '
                 f'fill="none" stroke="#5fd3e6" stroke-width="2"/>')
    X, Y = P(0, 0)
    o.append(f'<path d="M{X - 7:.1f} {Y:.1f}H{X + 7:.1f}M{X:.1f} {Y - 7:.1f}V{Y + 7:.1f}" stroke="#ff4d4d" '
             f'stroke-width="2.5"/>')
    o.append('</svg>')
    return '\n'.join(o)


def why_counts(cands):
    out = {}
    for c in cands:
        if c.get('why'):
            w = c['why']
            for word in (' trees', 'not flat'):
                if word in w:
                    w = 'trees' if word == ' trees' else 'not flat'
            out[w] = out.get(w, 0) + 1
    return ', '.join(f'{k} {v}' for k, v in sorted(out.items(), key=lambda kv: -kv[1])[:5])


def page(rows, title, note):
    css = """
:root { --bg: #0d0f12; --card: #171a1f; --line: #2a2e35; --ink: #f0f0f0; --muted: #b8bcc6; --dim: #8a909a;
  --orange: #f26b1d; --red: #e5533d; --amber: #ffd36b; }
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--ink); font: 15px/1.45 "Noto Sans", system-ui, sans-serif; }
header { padding: 20px 16px 8px; max-width: 1140px; margin: 0 auto; }
h1 { margin: 0 0 6px; font-size: 24px; } header p { margin: 4px 0; color: var(--muted); max-width: 900px; }
.key { display: flex; flex-wrap: wrap; gap: 14px; margin: 10px 0 4px; color: var(--muted); font-size: 13px; }
.key i { display: inline-block; width: 12px; height: 12px; vertical-align: -2px; margin-right: 5px; border-radius: 2px; }
table { border-collapse: collapse; width: 100%; font-size: 14px; margin: 8px 0 18px; }
td, th { text-align: left; padding: 6px 8px; border-bottom: 1px solid var(--line); vertical-align: top; }
th { color: var(--dim); font-weight: 600; font-size: 12px; text-transform: uppercase; letter-spacing: .08em; }
a { color: #8fb8ff; }
main { max-width: 1140px; margin: 0 auto; padding: 0 16px 40px; }
.card { background: var(--card); border: 1px solid var(--line); border-radius: 8px; padding: 14px; margin: 16px 0; }
.card h2 { margin: 0 0 2px; font-size: 18px; } .uses { color: var(--muted); font-size: 13px; }
.verdict { margin: 8px 0 10px; } .verdict b { color: var(--orange); }
.none { color: var(--red); font-weight: 600; }
.maps { display: flex; flex-wrap: wrap; gap: 12px; } .maps figure { margin: 0; flex: 1 1 340px; max-width: 540px; }
.maps svg { width: 100%; height: auto; display: block; border-radius: 6px; }
figcaption { color: var(--dim); font-size: 12px; margin-top: 4px; }
.why { color: var(--dim); font-size: 13px; }
"""
    out = [f'<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" '
           f'content="width=device-width, initial-scale=1"><title>{html.escape(title)}</title><style>{css}</style>'
           f'</head><body><header><h1>{html.escape(title)}</h1>{note}'
           '<div class="key"><span><i style="background:#f26b1d"></i>the park</span>'
           '<span><i style="background:#1f3b73;border-top:3px solid #f4f6fa"></i>your tent (white: its open side)'
           '</span><span><i style="background:#5b5f66"></i>other crews</span>'
           '<span><i style="background:#a08f6c"></i>gravel lanes laid</span>'
           '<span><i style="background:#5a5e64"></i>paved lanes laid</span>'
           '<span><i style="background:#62666d"></i>lanes marked on a lot</span><span><i style="background:#e5533d"></i>time control boards</span>'
           '<span><i style="background:#c9ccd2"></i>cars on show (parc exposé)</span>'
           '<span><i style="border:2px solid #5fd3e6;transform:rotate(45deg);width:9px;height:9px"></i>the rally\'s '
           'other places there</span>'
           '<span><i style="background:#ffd36b"></i>warning boards</span><span><i style="background:#ff4d4d">'
           '</i>the rally\'s point</span><span><i style="background:#f2c21d;opacity:.6"></i>runners-up</span>'
           '<span><i style="background:#4a4d51;border:1px solid #8a8d92"></i>parking lot</span>'
           '<span><i style="background:#7a6e64"></i>building</span><span><i style="background:#4f8a3f"></i>tree'
           '</span></div></header><main>']
    out.append('<table><tr><th>Place</th><th>For</th><th>On</th><th>From the point</th><th>Used by</th></tr>')
    for i, r in enumerate(rows):
        b = r['best']
        what = (f'{KIND_NAME[b["kind"]]}{" (smaller size)" if b.get("small") else ""}' if b
                else '<span class="none">nothing fits</span>')
        out.append(f'<tr><td><a href="#p{i}">{html.escape(r["place"]["name"])}</a></td><td>{PURPOSE[r["purpose"]]}</td>'
                   f'<td>{what}</td><td>{away(b)}</td><td class="why">{html.escape("; ".join(r["uses"]))}</td></tr>')
    out.append('</table>')
    for i, r in enumerate(rows):
        pl, b = r['place'], r['best']
        out.append(f'<section class="card" id="p{i}"><h2>{html.escape(pl["name"])} · {PURPOSE[r["purpose"]]}</h2>'
                   f'<div class="uses">{html.escape("; ".join(r["uses"]))} · {pl["lat"]:.5f}, {pl["lon"]:.5f}</div>')
        lay = (b or {}).get('layout') or {}
        if b and r['purpose'] == 'service' and lay.get('pitches') is not None:
            n = sum(1 for it in lay.get('items') or [] if it['kind'] == 'tent')
            want = r.get('cars')
            room = (f'all {n} crews of the field' if want and n >= want else
                    f'<span class="none">{n} of the field\'s {want} crews</span>, the most any spot here holds' if want
                    else f'{n} crews')
            where = 'a whole parking lot' if b.get('whole') else KIND_NAME[b['kind']]
            lanes = {'gravel': ', on gravel lanes laid for it', 'asphalt': ', on paved lanes laid for it'}.get(
                lay.get('surface'), '')
            ctl = ('one combined time control at its way in' if lay.get('combined')
                   else 'in and out by separate ways')
            out.append(f'<div class="verdict">On <b>{where}</b>, {away(b)} from the point: {room}{lanes}, {ctl}'
                       f'{route_note(lay)}{", %.0f %% slope" % (b["slope"] * 100) if b.get("slope") else ""}.</div>')
        elif b and r['purpose'] == 'parc':
            n = sum(1 for it in lay.get('items') or [] if it['kind'] == 'car')
            want = r.get('cars')
            room = (f'all {n} cars of the field' if want and n >= want else
                    f'<span class="none">{n} of the field\'s {want} cars</span>, the most any spot here holds' if want
                    else f'{n} cars')
            where = 'a whole parking lot' if b.get('whole') else KIND_NAME[b['kind']]
            out.append(f'<div class="verdict">On <b>{where}</b>, {away(b)} from the point: {room}{route_note(lay)}.</div>')
        elif b and b.get('whole'):
            ctl = ('one combined time control at its way in' if lay.get('combined')
                   else 'in and out by separate ways')
            out.append(f'<div class="verdict">On <b>a whole parking lot</b>, {away(b)} from the point: '
                       f'{lay.get("slots", 0)} crews, {ctl}{route_note(lay)}'
                       f'{", %d of the rally\'s places in it" % round(b["hits"] - (0.5 if in_poly(b["poly"], 0, 0) else 0)) if round(b.get("hits") or 0) >= 1 else ""}'
                       f'{", %.0f %% slope" % (b["slope"] * 100) if b.get("slope") else ""}.</div>')
        elif b:
            rr = b['rect']
            lay = b.get('layout') or {}
            out.append(f'<div class="verdict">On <b>{KIND_NAME[b["kind"]]}</b>, {math.hypot(rr["cx"], rr["cy"]):.0f} m '
                       f'from the point, {2 * rr["hl"]:.0f} x {2 * rr["hw"]:.0f} m, {lay.get("slots", 0)} crews a row'
                       f'{route_note(lay)}'
                       f'{", near a park" if b.get("nearPark") else ""}{", " + str(b.get("trees")) + " trees" if b.get("trees") else ""}'
                       f'{", %.0f %% slope" % (b["slope"] * 100) if b.get("slope") else ""}.</div>')
        else:
            out.append('<div class="verdict"><span class="none">Nothing fits within 300 m.</span></div>')
        if b:
            out.append(f'<div class="verdict">{ways_note(r, b)}</div>')
        ok = sum(1 for c in r['cands'] if not c.get('why'))
        out.append(f'<div class="why">{ok} spots passed of {len(r["cands"])} tried · failed: '
                   f'{html.escape(why_counts(r["cands"]))} · {r["dt"] * 1000:.0f} ms</div>')
        out.append('<div class="maps"><figure>')
        out.append(svg(r['world'], b, r['cands'], 0, 0, VIEW_M, 540, False, r['hints']))
        out.append(f'<figcaption>{2 * VIEW_M} m across; dashed circle: 300 m from the point</figcaption></figure>')
        if b:
            out.append('<figure>')
            zm = max(ZOOM_M, b['rect']['hl'] + 15) if b.get('whole') else ZOOM_M
            out.append(svg(r['world'], b, r['cands'], b['rect']['cx'], b['rect']['cy'], zm, 540, True, r['hints']))
            out.append(f'<figcaption>The park, {2 * zm:.0f} m across</figcaption></figure>')
        out.append('</div></section>')
    out.append('</main></body></html>')
    return '\n'.join(out)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('pack', help='a pack folder (with events/) or a release zip')
    ap.add_argument('--out', default='service-park-samples.html')
    ap.add_argument('--cache', default=str(Path.home() / '.cache' / 'earth_rally' / 'service_park'))
    ap.add_argument('--only', help='only places whose name has this in it')
    args = ap.parse_args()
    cache = Path(args.cache)
    lua = lua_runtime()
    sp = lua.eval("require('earthRally/servicePark')")
    places = stops_of(lua, pack_events(args.pack), args.pack)
    if args.only:
        places = [p for p in places if args.only.lower() in p['name'].lower()]
    print(f'{len(places)} places', file=sys.stderr)
    fs = [overture_fs()]
    # (the map data first, a few places at once: each takes a minute or so the first time)
    from concurrent.futures import ThreadPoolExecutor
    with ThreadPoolExecutor(2) as ex:
        list(ex.map(lambda p: load_map(p, cache, fs), places))
    rows = []
    for p in places:
        print(f'  {p["name"]} ({p["key"]})', file=sys.stderr)
        raw = load_map(p, cache, fs)
        world = world_of(p, raw, canopy_trees(p['lat'], p['lon'], cache))
        ground = ground_fn(p['lat'], p['lon'], cache)
        for purpose, uses in purposes(lua, sp, p).items():
            hints = hints_of(p, purpose)
            cars = field_of(p, uses)
            from_, to = ways_of(p, uses)
            best, cands, dt = run(lua, sp, world, ground, purpose, hints, GEOCODED_W if p.get('geocoded') else 1.0, cars,
                                  from_, to)
            print(f'    {purpose}: {best["kind"] if best else "NOTHING"}  {len(cands)} tried, {dt * 1000:.0f} ms',
                  file=sys.stderr)
            rows.append({'place': p, 'purpose': purpose, 'uses': uses, 'hints': hints, 'world': world, 'best': best,
                         'cars': cars, 'from': from_, 'to': to,
                         'cands': cands, 'dt': dt})
    note = (f'<p>The service park generator run outside the game at every place {len(rows)} stops use, on Overture '
            f'map data ({RELEASE}) and open elevation tiles. Generator version {sp.VERSION}.</p>'
            '<p>Trees are the canopy model\'s tree tops, the source BeamNG.Earth uses, so they should match the '
            'game closely.</p>')
    Path(args.out).write_text(page(rows, 'Service park samples', note), encoding='utf-8')
    print(f'wrote {args.out}', file=sys.stderr)


if __name__ == '__main__':
    main()
