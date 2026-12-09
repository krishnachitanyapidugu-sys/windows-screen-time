"""Browser Screen Time - local dashboard server.

Reads:
  activity.tsv  - written by tracker.ps1 (accurate: focused-window time, every 5 s)
  log.csv       - older YouTube-only log
  Chrome/Brave History DBs (all profiles) - used to name sites, and to estimate
                  days from before the tracker was running.
Serves the dashboard on http://127.0.0.1:8765 (this computer only).
"""
import glob, json, os, re, shutil, socket, sqlite3, sys, tempfile, threading, time, webbrowser
from collections import defaultdict
from datetime import date, datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

PORT = 8765
DIR = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(os.environ.get("LOCALAPPDATA", DIR), "ScreenTime")
ACTIVITY = os.path.join(DATA, "activity.tsv")
LEGACY = os.path.join(DATA, "log.csv")
LOCAL = os.environ.get("LOCALAPPDATA", "")
ROOTS = {"chrome": os.path.join(LOCAL, r"Google\Chrome\User Data"),
         "brave": os.path.join(LOCAL, r"BraveSoftware\Brave-Browser\User Data")}
WIN_EPOCH = 11644473600
VISIT_CAP = 3 * 3600          # a single history visit never counts for more than 3 h
SESSION_GAP = 5 * 60          # a gap longer than this starts a new session

CATEGORIES = {
    "Entertainment": ["youtube.com", "netflix.com", "primevideo.com", "hotstar.com", "jiocinema.com", "twitch.tv",
                      "spotify.com", "music.youtube.com", "soundcloud.com", "disneyplus.com", "crunchyroll.com", "9gag.com"],
    "Social": ["instagram.com", "facebook.com", "x.com", "twitter.com", "reddit.com", "linkedin.com", "web.whatsapp.com",
               "web.telegram.org", "discord.com", "snapchat.com", "threads.net", "quora.com", "pinterest.com"],
    "Productivity & AI": ["github.com", "gitlab.com", "docs.google.com", "drive.google.com", "notion.so", "claude.ai",
                          "chatgpt.com", "chat.openai.com", "gemini.google.com", "stackoverflow.com", "leetcode.com",
                          "vercel.com", "figma.com", "supabase.com", "console.cloud.google.com", "play.google.com",
                          "localhost", "calendar.google.com", "clickup.com", "app.clickup.com", "perplexity.ai"],
    "Communication": ["mail.google.com", "outlook.live.com", "outlook.office.com", "meet.google.com", "zoom.us", "slack.com"],
    "Shopping": ["amazon.in", "amazon.com", "flipkart.com", "myntra.com", "meesho.com", "swiggy.com", "zomato.com"],
    "News & Reading": ["medium.com", "news.google.com", "wikipedia.org", "en.wikipedia.org", "timesofindia.indiatimes.com",
                       "ndtv.com", "substack.com"],
    "Jobs": ["naukri.com", "indeed.com", "glassdoor.com", "wellfound.com"],
}
CAT_OF = {d: c for c, ds in CATEGORIES.items() for d in ds}
TITLE_SUFFIX_SITES = {"YouTube": "youtube.com", "YouTube Music": "music.youtube.com", "Netflix": "netflix.com",
                      "Gmail": "mail.google.com", "Google Search": "google.com", "Instagram": "instagram.com",
                      "LinkedIn": "linkedin.com", "Reddit": "reddit.com", "GitHub": "github.com", "X": "x.com",
                      "Claude": "claude.ai", "ChatGPT": "chatgpt.com", "Spotify": "spotify.com", "WhatsApp": "web.whatsapp.com"}


BROWSERS = {"chrome": "Chrome", "brave": "Brave"}
APPS_FILE = os.path.join(DATA, "apps.tsv")
ICON_DIR = os.environ.get("SCREENTIME_ICONS") or os.path.join(DATA, "icons")
APP_NAMES = {"code": "VS Code", "explorer": "File Explorer", "windowsterminal": "Terminal", "claude": "Claude",
             "powershell": "PowerShell", "cmd": "Command Prompt", "studio64": "Android Studio", "msedge": "Edge",
             "winword": "Word", "excel": "Excel", "powerpnt": "PowerPoint", "olk": "Outlook", "ms-teams": "Teams",
             "applicationframehost": "Windows app", "systemsettings": "Settings", "notepad": "Notepad"}
APP_CATS = {
    "Productivity & AI": ["code", "cursor", "windsurf", "devenv", "idea64", "pycharm64", "webstorm64", "studio64",
                          "windowsterminal", "powershell", "pwsh", "cmd", "claude", "chatgpt", "notion", "obsidian",
                          "winword", "excel", "powerpnt", "onenote", "figma", "postman", "docker desktop", "github desktop",
                          "notepad", "notepad++", "sublime_text", "acrobat", "sumatrapdf"],
    "Social": ["discord", "whatsapp", "whatsapp.root", "telegram", "signal", "instagram", "messenger"],
    "Communication": ["slack", "teams", "ms-teams", "zoom", "outlook", "olk", "thunderbird", "skype"],
    "Entertainment": ["spotify", "vlc", "netflix", "mpc-hc64", "potplayermini64", "applemusic", "primevideo"],
    "Games": ["steam", "epicgameslauncher", "riotclientservices", "minecraft", "javaw", "valorant"],
    "Utilities": ["explorer", "systemsettings", "taskmgr", "snippingtool", "control", "mmc", "regedit", "calculatorapp"],
}
APP_CAT_OF = {p: c for c, ps in APP_CATS.items() for p in ps}


def load_app_names():
    names = {}
    if os.path.exists(APPS_FILE):
        with open(APPS_FILE, encoding="utf-8-sig", errors="replace") as f:
            for line in f:
                p = line.rstrip("\r\n").split("\t")
                if len(p) >= 2 and p[1]:
                    names[p[0]] = p[1]
    return names


def app_name(proc, title, names):
    if proc == "applicationframehost" and title:      # UWP apps: the window title is the app name
        return title.split(" - ")[-1].strip()
    if proc in APP_NAMES:
        return APP_NAMES[proc]
    n = names.get(proc, proc)
    return re.sub(r"\s*(Desktop|Application|executable|\.exe)$", "", n, flags=re.I) or proc


def category(domain):
    if domain in CAT_OF:
        return CAT_OF[domain]
    parts = domain.split(".")
    for i in range(1, len(parts) - 1):
        if ".".join(parts[i:]) in CAT_OF:
            return CAT_OF[".".join(parts[i:])]
    return "Other"


def norm_domain(url):
    try:
        host = urlparse(url).hostname or ""
    except ValueError:
        return ""
    for p in ("www.", "m."):
        if host.startswith(p):
            host = host[len(p):]
    if url.startswith(("chrome://newtab", "brave://newtab", "chrome-search://")):
        return "New Tab"
    return host


def norm_title(t):
    t = re.sub(r"\s-\s(Google Chrome|Brave)(\s-\s.*)?$", "", t or "")
    t = re.sub(r"^\(\d+\+?\)\s*", "", t)           # "(3) Inbox" -> "Inbox"
    return t.strip()


# ---------------------------------------------------------------- history cache
class History:
    def __init__(self):
        self.lock = threading.Lock()
        self.loaded_at = 0
        self.title_to_domain = {}
        self.visits = []           # (unix_start, seconds, browser, domain, title)
        self.icon_dbs = []

    def refresh(self, force=False):
        with self.lock:
            if not force and time.time() - self.loaded_at < 120:
                return
            tmp = tempfile.mkdtemp(prefix="bst_")
            t2d, t2d_when, visits, icon_dbs = {}, {}, [], []
            for browser, root in ROOTS.items():
                for i, hist in enumerate(glob.glob(os.path.join(root, "*", "History"))):
                    copy = os.path.join(tmp, f"{browser}{i}.db")
                    try:
                        shutil.copy2(hist, copy)
                        con = sqlite3.connect(copy)
                        for url, title, last in con.execute(
                                "SELECT url, title, last_visit_time FROM urls WHERE title != ''"):
                            nt = norm_title(title)
                            if nt and last > t2d_when.get(nt, -1):
                                t2d[nt], t2d_when[nt] = norm_domain(url), last
                        since = int((time.time() - 120 * 86400 + WIN_EPOCH) * 1e6)
                        for vt, dur, url, title, trans in con.execute(
                                """SELECT v.visit_time, v.visit_duration, u.url, u.title, v.transition
                                   FROM visits v JOIN urls u ON u.id = v.url WHERE v.visit_time > ?""", (since,)):
                            if (trans & 0xFF) in (3, 4):        # sub-frames, not real page views
                                continue
                            d = norm_domain(url)
                            if not d or url.startswith(("chrome://", "brave://", "chrome-extension://")) and d != "New Tab":
                                continue
                            visits.append((vt / 1e6 - WIN_EPOCH, min((dur or 0) / 1e6, VISIT_CAP), browser, d,
                                           norm_title(title) or d))
                        con.close()
                    except (OSError, sqlite3.Error):
                        pass
                    fav = os.path.join(os.path.dirname(hist), "Favicons")
                    if os.path.exists(fav):
                        fcopy = os.path.join(tmp, f"{browser}{i}_fav.db")
                        try:
                            shutil.copy2(fav, fcopy)
                            icon_dbs.append(fcopy)
                        except OSError:
                            pass
            visits.sort()
            # Approximate "what was on screen": a visit ends when the next page (any browser) is opened.
            trimmed = []
            for i, (s, dur, b, d, t) in enumerate(visits):
                nxt = visits[i + 1][0] if i + 1 < len(visits) else s + dur
                sec = max(0.0, min(dur, nxt - s))
                if sec > 0:
                    trimmed.append((s, sec, b, d, t))
            old = self.icon_dbs
            self.title_to_domain, self.visits, self.icon_dbs = t2d, trimmed, icon_dbs
            self.loaded_at = time.time()
            for f in old:
                try: os.remove(f)
                except OSError: pass

    def domain_for(self, title):
        nt = norm_title(title)
        if not nt:
            return "Unknown", nt
        if nt in ("New Tab", "New tab"):
            return "New Tab", nt
        if nt in self.title_to_domain:
            return self.title_to_domain[nt], nt
        segs = re.split(r"\s[-|–—]\s", nt)
        last = segs[-1].strip()
        if last in TITLE_SUFFIX_SITES:
            return TITLE_SUFFIX_SITES[last], nt
        # unknown page: use the page's own site name (last " - " segment) if it has one
        return (last if len(segs) > 1 and len(last) <= 40 else "Other pages"), nt

    def icon(self, domain):
        for db in self.icon_dbs:
            try:
                con = sqlite3.connect(db)
                row = con.execute(
                    """SELECT fb.image_data FROM icon_mapping im JOIN favicon_bitmaps fb ON fb.icon_id = im.icon_id
                       WHERE im.page_url LIKE ? OR im.page_url LIKE ? OR im.page_url LIKE ?
                       ORDER BY fb.width DESC LIMIT 1""",
                    (f"https://{domain}/%", f"https://www.{domain}/%", f"http://{domain}/%")).fetchone()
                con.close()
                if row and row[0]:
                    return row[0]
            except sqlite3.Error:
                pass
        return None


HIST = History()


# ---------------------------------------------------------------- tracked data
def tracked_segments():
    """List of (unix_start, seconds, browser, mode, raw_title)."""
    segs = []
    if os.path.exists(ACTIVITY):
        with open(ACTIVITY, encoding="utf-8-sig", errors="replace") as f:
            for line in f:
                p = line.rstrip("\r\n").split("\t", 4)
                if len(p) < 5:
                    continue
                try:
                    ts = datetime.strptime(p[0], "%Y-%m-%d %H:%M").timestamp()
                    segs.append((ts, min(60, int(p[2])), p[1], p[3], p[4]))
                except ValueError:
                    pass
    first_new = min((s[0] for s in segs), default=None)
    if os.path.exists(LEGACY):
        with open(LEGACY, encoding="utf-8-sig") as f:
            for line in f.readlines()[1:]:
                p = line.strip().split(",")
                try:
                    ts = datetime.strptime(p[0], "%Y-%m-%d %H:%M").timestamp()
                except (ValueError, IndexError):
                    continue
                if first_new is None or ts < first_new:
                    segs.append((ts, min(60, int(p[2])), p[1], "active", "YouTube - YouTube"))
    segs.sort()
    return segs


def day_bounds(d):
    s = datetime(d.year, d.month, d.day).timestamp()
    return s, s + 86400


# ---------------------------------------------------------------- demo data (for screenshots)
DEMO = os.environ.get("SCREENTIME_DEMO") == "1"
DEMO_ITEMS = [  # (weight, app, proc, domain or None, title, category)
    (14, "Chrome", "chrome", "youtube.com", "Lo-fi beats to code to - YouTube", "Entertainment"),
    (9, "Chrome", "chrome", "github.com", "Pull requests · my-project", "Productivity & AI"),
    (8, "Chrome", "chrome", "chatgpt.com", "ChatGPT", "Productivity & AI"),
    (7, "Chrome", "chrome", "reddit.com", "r/windows11", "Social"),
    (6, "Chrome", "chrome", "x.com", "Home / X", "Social"),
    (5, "Chrome", "chrome", "mail.google.com", "Inbox", "Communication"),
    (4, "Chrome", "chrome", "stackoverflow.com", "How to center a div", "Productivity & AI"),
    (4, "Brave", "brave", "netflix.com", "Netflix", "Entertainment"),
    (3, "Brave", "brave", "linkedin.com", "Feed | LinkedIn", "Social"),
    (3, "Chrome", "chrome", "docs.google.com", "Project plan - Google Docs", "Productivity & AI"),
    (14, "VS Code", "code", None, "app.tsx - my-project", "Productivity & AI"),
    (6, "Terminal", "windowsterminal", None, "npm run dev", "Productivity & AI"),
    (5, "WhatsApp", "whatsapp", None, "WhatsApp", "Social"),
    (4, "File Explorer", "explorer", None, "Downloads", "Utilities"),
    (3, "VLC media player", "vlc", None, "movie.mkv", "Entertainment"),
    (3, "Microsoft Teams", "ms-teams", None, "Standup | Teams", "Communication"),
]


def demo_collect(d):
    import random
    rnd = random.Random(d.toordinal())
    start, end = day_bounds(d)
    stop = min(end - 900, time.time()) if d == date.today() else end - 900
    t = start + 8 * 3600 + rnd.randint(0, 5400)
    weights = [w * (1.6 if d.weekday() >= 5 and cat in ("Entertainment", "Social") else 1)
               for w, _, _, _, _, cat in DEMO_ITEMS]
    out = []
    while t < stop:
        _, app, proc, dom, title, cat = rnd.choices(DEMO_ITEMS, weights)[0]
        length = rnd.randint(4, 38) * 60
        for m in range(0, length, 60):
            if t + m >= stop:
                break
            out.append(dict(ts=t + m, sec=60, browser=proc if dom else "apps", app=app, proc=proc, domain=dom,
                            title=title, mode="active", source="tracked", cat=cat))
        t += length + rnd.choice([0, 0, 60, 120, 300, 900, 1800, 3600 if rnd.random() < .15 else 0])
    return out, "tracked", start - 30 * 86400


def collect(d):
    """All usage segments for one day: list of dict(ts, sec, browser, domain, title, mode, source)."""
    if DEMO:
        return demo_collect(d)
    HIST.refresh()
    start, end = day_bounds(d)
    tracked = tracked_segments()
    track_start = tracked[0][0] if tracked else None
    names = load_app_names()
    out = []
    for ts, sec, proc, mode, title in tracked:
        if not (start <= ts < end):
            continue
        if proc in BROWSERS:
            dom, nt = HIST.domain_for(title)
            out.append(dict(ts=ts, sec=sec, browser=proc, app=BROWSERS[proc], proc=proc, domain=dom,
                            title=nt or dom, mode=mode, source="tracked", cat=category(dom)))
        else:
            app = app_name(proc, title, names)
            t = re.sub(r"\s[-–—]\s[^-–—]*$", "", title).strip() if " - " in title else title.strip()
            out.append(dict(ts=ts, sec=sec, browser="apps", app=app, proc=proc, domain=None,
                            title=t or app, mode=mode, source="tracked", cat=APP_CAT_OF.get(proc, "Other")))
    hist_until = end if track_start is None else min(end, track_start)
    for s, sec, b, dom, title in HIST.visits:
        if s >= hist_until or s + sec <= start:
            continue
        a, z = max(s, start), min(s + sec, hist_until)
        if z > a:
            out.append(dict(ts=a, sec=z - a, browser=b, app=BROWSERS[b], proc=b, domain=dom, title=title,
                            mode="history", source="history", cat=category(dom)))
    out.sort(key=lambda x: x["ts"])
    if not out:
        src = "none"
    elif all(o["source"] == "tracked" for o in out):
        src = "tracked"
    elif all(o["source"] == "history" for o in out):
        src = "history"
    else:
        src = "mixed"
    return out, src, track_start


def split_hours(ts, sec):
    """Yield (hour, seconds) for a segment that may cross hour boundaries."""
    while sec > 0:
        dt = datetime.fromtimestamp(ts)
        nxt = (dt.replace(minute=0, second=0, microsecond=0) + timedelta(hours=1)).timestamp()
        take = min(sec, nxt - ts)
        yield dt.hour, take
        ts, sec = ts + take, sec - take


_CACHE = {}


def summarize(d):
    """Past days never change, so cache them (a few minutes, in case history is still being read)."""
    if d < date.today():
        hit = _CACHE.get(d)
        if hit and time.time() - hit[0] < 600:
            return hit[1]
    out = _summarize(d)
    if d < date.today():
        _CACHE[d] = (time.time(), out)
    return out


def days(start, n):
    out = []
    for i in range(n):
        d = start + timedelta(days=i)
        if d > date.today():
            out.append(dict(date=d.isoformat(), total=0, categories=[], future=True))
            continue
        s = summarize(d)
        out.append(dict(date=d.isoformat(), total=s["total"], categories=s["categories"], source=s["source"]))
    return out


def _summarize(d):
    segs, src, track_start = collect(d)
    total = sum(s["sec"] for s in segs)
    by_browser, by_cat, by_mode = defaultdict(float), defaultdict(float), defaultdict(float)
    hourly = [{"chrome": 0.0, "brave": 0.0, "apps": 0.0} for _ in range(24)]
    hourly_cat = [defaultdict(float) for _ in range(24)]
    sites, apps = {}, {}
    for s in segs:
        by_browser[s["browser"]] += s["sec"]
        by_mode[s["mode"]] += s["sec"]
        by_cat[s["cat"]] += s["sec"]
        hours = list(split_hours(s["ts"], s["sec"]))
        for h, sec in hours:
            hourly[h][s["browser"]] += sec
            hourly_cat[h][s["cat"]] += sec

        a = apps.setdefault(s["app"], dict(name=s["app"], proc=s["proc"], category=s["cat"] if s["domain"] is None else "Browser",
                                           seconds=0.0, opens=0, hourly=[0.0] * 24, first=s["ts"], last=s["ts"],
                                           items=defaultdict(float), web=s["domain"] is not None))
        a["seconds"] += s["sec"]
        a["last"] = max(a["last"], s["ts"] + s["sec"])
        a["items"][s["domain"] if s["domain"] is not None else s["title"]] += s["sec"]
        for h, sec in hours:
            a["hourly"][h] += sec
        if s["domain"] is None:
            continue

        site = sites.setdefault(s["domain"], dict(domain=s["domain"], category=s["cat"], seconds=0.0, visits=0,
                                                   browsers=defaultdict(float), pages=defaultdict(float),
                                                   hourly=[0.0] * 24, first=s["ts"], last=s["ts"],
                                                   background=0.0))
        site["seconds"] += s["sec"]
        site["browsers"][s["browser"]] += s["sec"]
        site["pages"][s["title"]] += s["sec"]
        site["last"] = max(site["last"], s["ts"] + s["sec"])
        if s["mode"] == "background":
            site["background"] += s["sec"]
        for h, sec in hours:
            site["hourly"][h] += sec

    # sessions, switching, and how many times you opened each app / site
    sessions, cur, switches = [], None, 0
    prev_unit, prev_app = None, None
    for s in segs:
        if cur and s["ts"] - cur["end"] <= SESSION_GAP:
            cur["end"] = max(cur["end"], s["ts"] + s["sec"]); cur["active"] += s["sec"]
        else:
            if cur: sessions.append(cur)
            cur = dict(start=s["ts"], end=s["ts"] + s["sec"], active=s["sec"])
        unit = s["domain"] or s["app"]
        if prev_unit is not None and unit != prev_unit:
            switches += 1
        if unit != prev_unit and s["domain"] is not None:
            sites[s["domain"]]["visits"] += 1
        if s["app"] != prev_app:
            apps[s["app"]]["opens"] += 1
        prev_unit, prev_app = unit, s["app"]
    if cur: sessions.append(cur)

    site_list = []
    for site in sorted(sites.values(), key=lambda x: -x["seconds"]):
        pages = sorted(site["pages"].items(), key=lambda x: -x[1])
        site_list.append(dict(domain=site["domain"], category=site["category"], seconds=round(site["seconds"]),
                              visits=site["visits"], browsers={k: round(v) for k, v in site["browsers"].items()},
                              background=round(site["background"]),
                              hourly=[round(x) for x in site["hourly"]], first=site["first"], last=site["last"],
                              pages=[dict(title=t, seconds=round(v)) for t, v in pages[:40]],
                              page_count=len(pages)))
    app_list = []
    for a in sorted(apps.values(), key=lambda x: -x["seconds"]):
        items = sorted(a["items"].items(), key=lambda x: -x[1])
        app_list.append(dict(name=a["name"], proc=a["proc"], category=a["category"], web=a["web"],
                             seconds=round(a["seconds"]), opens=a["opens"], first=a["first"], last=a["last"],
                             hourly=[round(x) for x in a["hourly"]], item_count=len(items),
                             items=[dict(title=t, seconds=round(v)) for t, v in items[:25]]))
    busiest = max(range(24), key=lambda h: sum(hourly[h].values())) if total else None
    longest = max(sessions, key=lambda x: x["end"] - x["start"]) if sessions else None
    return dict(
        date=d.isoformat(), source=src, track_start=track_start, total=round(total),
        by_browser={k: round(v) for k, v in by_browser.items()},
        by_mode={k: round(v) for k, v in by_mode.items()},
        categories=sorted(([k, round(v)] for k, v in by_cat.items()), key=lambda x: -x[1]),
        hourly=[{k: round(v) for k, v in h.items()} for h in hourly],
        hourly_cat=[{k: round(v) for k, v in h.items()} for h in hourly_cat],
        sites=site_list, apps=app_list,
        first_use=segs[0]["ts"] if segs else None, last_use=(segs[-1]["ts"] + segs[-1]["sec"]) if segs else None,
        sessions=len(sessions), switches=switches, busiest_hour=busiest,
        longest_session=dict(start=longest["start"], end=longest["end"]) if longest else None,
    )


def week(end_d, start_d=None):
    """Totals and top apps/sites for start..end (default: the 7 days ending at end), plus the 7 days before it."""
    if start_d is None:
        start_d = end_d - timedelta(days=6)
    end_d = min(end_d, date.today())
    span = (end_d - start_d).days + 1
    days, prev_total = [], 0
    site_totals, cat_totals, app_totals, app_meta = defaultdict(float), defaultdict(float), defaultdict(float), {}
    for i in range(1, 8):
        prev_total += summarize(start_d - timedelta(days=i))["total"]
    for i in range(span):
        d = start_d + timedelta(days=i)
        s = summarize(d)
        days.append(dict(date=d.isoformat(), total=s["total"], source=s["source"],
                         top=[[x["name"], x["seconds"]] for x in s["apps"][:3]] +
                             [["· " + x["domain"], x["seconds"]] for x in s["sites"][:4]],
                         by_browser=s["by_browser"]))
        for x in s["sites"]:
            site_totals[x["domain"]] += x["seconds"]
        for x in s["apps"]:
            app_totals[x["name"]] += x["seconds"]
            app_meta[x["name"]] = (x["proc"], x["category"])
        for c, v in s["categories"]:
            cat_totals[c] += v
    return dict(days=days, total=sum(x["total"] for x in days), prev_total=prev_total,
                sites=sorted(([k, round(v), category(k)] for k, v in site_totals.items()), key=lambda x: -x[1])[:25],
                apps=sorted(([k, round(v), app_meta[k][0], app_meta[k][1]] for k, v in app_totals.items()),
                            key=lambda x: -x[1])[:20],
                categories=sorted(([k, round(v)] for k, v in cat_totals.items()), key=lambda x: -x[1]))

# ---------------------------------------------------------------- http
LAST_HIT = [time.time()]
ICON_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
<rect width="64" height="64" rx="15" fill="#5b4bd6"/>
<path d="M20 14h24M20 50h24M22 14c0 10 10 12 10 18s-10 8-10 18M42 14c0 10-10 12-10 18s10 8 10 18"
 stroke="#fff" stroke-width="4" fill="none" stroke-linecap="round"/>
<path d="M26 46c2-4 4-6 6-6s4 2 6 6z" fill="#fff"/></svg>"""


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, body, ctype="application/json"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "max-age=86400" if ctype.startswith("image/") else "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        LAST_HIT[0] = time.time()
        u = urlparse(self.path)
        q = parse_qs(u.query)
        try:
            if u.path in ("/", "/index.html"):
                with open(os.path.join(DIR, "dashboard.html"), "rb") as f:
                    return self.send(200, f.read(), "text/html; charset=utf-8")
            if u.path == "/api/day":
                d = date.fromisoformat(q.get("date", [date.today().isoformat()])[0])
                return self.send(200, json.dumps(summarize(d)).encode())
            if u.path == "/api/days":
                start = date.fromisoformat(q.get("start", [date.today().isoformat()])[0])
                n = max(1, min(31, int(q.get("n", ["7"])[0])))
                return self.send(200, json.dumps(days(start, n)).encode())
            if u.path == "/api/week":
                d = date.fromisoformat(q.get("end", [date.today().isoformat()])[0])
                st = q.get("start", [None])[0]
                return self.send(200, json.dumps(week(d, date.fromisoformat(st) if st else None)).encode())
            if u.path == "/api/icon":
                img = HIST.icon(q.get("domain", [""])[0])
                if img:
                    ctype = "image/png" if img[:4] == b"\x89PNG" else "image/x-icon"
                    return self.send(200, img, ctype)
                return self.send(404, b"")
            if u.path == "/api/appicon":
                proc = re.sub(r"[^\w.+ -]", "", q.get("proc", [""])[0])
                f = os.path.join(ICON_DIR, proc + ".png")
                if proc and os.path.exists(f):
                    with open(f, "rb") as fh:
                        return self.send(200, fh.read(), "image/png")
                return self.send(404, b"")
            if u.path == "/manifest.json":
                return self.send(200, json.dumps({"name": "Screen Time", "short_name": "Screen Time", "start_url": "/",
                                                  "display": "standalone", "background_color": "#0b0c10",
                                                  "theme_color": "#0b0c10",
                                                  "icons": [{"src": "/icon.svg", "sizes": "any", "type": "image/svg+xml"}]}).encode(),
                                 "application/manifest+json")
            if u.path == "/icon.svg":
                return self.send(200, ICON_SVG.encode(), "image/svg+xml")
            if u.path == "/api/ping":
                return self.send(200, b'"ok"')
            self.send(404, b'"not found"')
        except Exception as e:  # keep the server alive
            self.send(500, json.dumps({"error": str(e)}).encode())


def port_in_use():
    with socket.socket() as s:
        return s.connect_ex(("127.0.0.1", PORT)) == 0


def open_app_window(url):
    """Open the dashboard as its own app window (no tabs/address bar), like a native app."""
    import subprocess
    pf, pf86 = os.environ.get("ProgramFiles", ""), os.environ.get("ProgramFiles(x86)", "")
    candidates = [os.path.join(pf86, r"Microsoft\Edge\Application\msedge.exe"),
                  os.path.join(pf, r"Microsoft\Edge\Application\msedge.exe"),
                  os.path.join(pf, r"Google\Chrome\Application\chrome.exe"),
                  os.path.join(LOCAL, r"Google\Chrome\Application\chrome.exe")]
    for exe in candidates:
        if os.path.exists(exe):
            subprocess.Popen([exe, f"--app={url}", "--window-size=1240,900"])
            return
    webbrowser.open(url)


def main():
    url = f"http://127.0.0.1:{PORT}/"
    if port_in_use():
        if "--no-browser" not in sys.argv:
            open_app_window(url)
        return
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    def idle_shutdown():                    # stop after 2 h with nobody looking
        while time.time() - LAST_HIT[0] < 7200:
            time.sleep(60)
        srv.shutdown()
    threading.Thread(target=idle_shutdown, daemon=True).start()
    threading.Thread(target=HIST.refresh, args=(True,), daemon=True).start()
    if "--no-browser" not in sys.argv:
        threading.Timer(0.8, lambda: open_app_window(url)).start()
    srv.serve_forever()


if __name__ == "__main__":
    main()
