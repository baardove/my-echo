# Norwegian Artists → Lidarr (Standalone Web UI)

A simple, zero-dependency, standalone Python 3 web app for searching Norwegian artists, adding them to Lidarr (into the exact same music library root folder as the rest of your music), and monitoring their download & import progression live.

## Features

- **📚 Norwegian Wikipedia, Spotify, NRK & SNL Sources (No API Key Required):**
  - Pull artists directly from `no.wikipedia.org` categories (`Kategori:Norske sangere`, `Kategori:Norske musikkgrupper`, `Kategori:Norske popgrupper`, `Kategori:Norske rockegrupper`, `Kategori:Norske visesangere`, `Kategori:Norske hiphopgrupper`, etc.) with optional subcategory crawling and name filtering.
  - Extract every unique artist from any public Spotify playlist URL (pre-seeded with `https://open.spotify.com/playlist/6KvurbFc68DTA8gO4tOZsi`).
  - Extract ranked & encyclopedic artist lists directly from **NRK** (`https://www.nrk.no/kultur/tidenes-beste-norske-band_artist-1.1451178`) and **Store norske leksikon** (`https://snl.no/.taxonomy/10420`).
  - Paste any custom list of artist names (e.g. copied from AllMusic or a chart) to verify and batch-add.
  - Automatically skips artists already in Lidarr and offers 1-click **🚀 Fetch & Start Lidarr Searches** to add all new matches and immediately trigger Lidarr album searches.
- **✨ AI Model Discovery & Auto-Search (Gemini, OpenAI/Compatible, or Local Ollama):** Describe the Norwegian artists you want in plain English or Norwegian (or click a preset like *Classic Norsk Rock*, *Viser & Folk*, *Trønderrock*, *Norsk Hip-Hop*, *Bergen Wave*), choose an audience focus (*Norwegian domestic* vs *International*), automatically skip artists already in your Lidarr library, verify every suggestion on MusicBrainz, and either review them or click **🚀 Find & Start Lidarr Searches**.
- **🔍 Manual MusicBrainz Norwegian search:** Filter by `country:NO` / `area:Norway` with name search (including `æ/ø/å` and aliases), genre chips, artist type filter, and pagination.
- **Live Lidarr cross-check:** Search results immediately show whether each artist is already in Lidarr and how many tracks are imported.
- **Single or batch add to Lidarr:** Add one artist, add selected checkboxes, or **Add All New** from a search page. Resolves exact MusicBrainz IDs (`lidarr:<mbid>`) so Lidarr always matches the right artist.
- **Same music library as the rest:** Uses your existing Lidarr **Root Folder**, **Quality Profile**, and **Metadata Profile**, so every imported album lands directly in the same music library folder. Optionally applies a `norwegian` tag in Lidarr without changing folder structure.
- **Live progression monitor:** Auto-refreshes every 5 seconds showing active Lidarr search/refresh tasks, download queue progress & ETA, per-artist completion bars (`trackFileCount / trackCount`), album-level drill-down with 1-click album search, and recent import history.
- **Optional My Echo Server auto-nudge:** If you enter your Echo Server URL and 6-digit Pairing PIN, the app automatically nudges Echo (`/api/v2/webhooks/lidarr`) whenever newly imported tracks appear for a tracked artist — plus provides a manual **Scan Echo Library** button.

## Quick Start

Requires Python 3.9+ (standard library only — no `pip install` or Node build needed).

```bash
python3 tools/norwegian-lidarr/norwegian_lidarr.py
```

Your browser will open automatically at `http://127.0.0.1:8765`.

On first launch, open **⚙ Settings** (auto-opened if unconfigured) and enter:
1. **Lidarr URL** (e.g. `http://192.168.1.50:8686`)
2. **Lidarr API Key** (`Lidarr → Settings → General → Security`)
3. Click **Save & Test Connection** — Root Folder, Quality Profile, and Metadata Profile populate automatically from Lidarr.
4. *(Optional)* Add your **My Echo Server URL** + **6-digit Pairing PIN** to auto-index new imports into Echo.

## CLI Options & Environment Variables

```bash
python3 tools/norwegian-lidarr/norwegian_lidarr.py \
  --host 0.0.0.0 \
  --port 8765 \
  --no-browser
```

Supported environment variables:

| Variable | Description |
| --- | --- |
| `LIDARR_URL` | Lidarr base URL (e.g. `http://192.168.1.50:8686`) |
| `LIDARR_API_KEY` | Lidarr API key |
| `LIDARR_ROOT_FOLDER` | Default Lidarr root folder path |
| `LIDARR_QUALITY_PROFILE_ID` | Default Lidarr quality profile ID |
| `LIDARR_METADATA_PROFILE_ID` | Default Lidarr metadata profile ID |
| `LIDARR_TAG` | Optional Lidarr tag label (default: `norwegian`) |
| `ECHO_SERVER_URL` | Optional My Echo Server URL (e.g. `http://192.168.1.50:48721`) |
| `ECHO_SERVER_PIN` | Optional My Echo Server 6-digit Pairing PIN |
| `NORWEGIAN_LIDARR_DATA_DIR` | Config/state directory (default: `~/.config/norwegian-lidarr`) |

Settings (with `0600` permissions) and tracked artists are stored outside the git repository in `~/.config/norwegian-lidarr/`.

## Running Tests

```bash
python3 -m unittest discover -s tools/norwegian-lidarr -p "test_*.py" -v
```
