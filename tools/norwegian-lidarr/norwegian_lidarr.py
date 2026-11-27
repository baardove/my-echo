#!/usr/bin/env python3
"""
Norwegian Artists → Lidarr (Standalone Web UI)
==============================================

A zero-dependency, standalone Python 3 web application to:
1. Search & discover Norwegian artists via MusicBrainz (country:NO / area:Norway)
2. Cross-check results live against your existing Lidarr library
3. Add single artists or entire search selections to Lidarr using your exact
   same music library Root Folder, Quality Profile, and Metadata Profile
4. Monitor live download, search, and import progression per artist & album
5. Optionally nudge My Echo Server to index newly imported artists immediately

Usage:
    python3 tools/norwegian-lidarr/norwegian_lidarr.py
    python3 tools/norwegian-lidarr/norwegian_lidarr.py --port 8765 --no-browser

Environment variables (optional; can also be configured in the Web UI):
    LIDARR_URL                  e.g. http://192.168.1.50:8686
    LIDARR_API_KEY              Lidarr Settings → General → Security
    LIDARR_ROOT_FOLDER          Default root folder (must match your library)
    LIDARR_QUALITY_PROFILE_ID   Numeric Lidarr quality profile ID
    LIDARR_METADATA_PROFILE_ID  Numeric Lidarr metadata profile ID
    LIDARR_TAG                  Optional Lidarr tag (default: norwegian)
    ECHO_SERVER_URL             Optional My Echo Server URL (e.g. http://192.168.1.50:48721)
    ECHO_SERVER_PIN             Optional My Echo Server 6-digit Pairing PIN
    NORWEGIAN_LIDARR_DATA_DIR   Config/state directory (default: ~/.config/norwegian-lidarr)
"""

from __future__ import annotations

import argparse
import html
import json
import os
import re
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import webbrowser
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

APP_NAME = "Norwegian Artists → Lidarr"
APP_VERSION = "1.1.0"
USER_AGENT = f"EchoNorwegianLidarr/{APP_VERSION} (https://github.com/baardove/my-echo)"

AI_DEFAULT_MODELS: Dict[str, str] = {
    "gemini": "gemini-2.5-flash",
    "openai": "gpt-4o-mini",
    "ollama": "llama3.2",
}

GENRE_TAG_MAP: Dict[str, List[str]] = {
    "rock": ["rock", "norwegian rock", "alternative rock", "indie rock", "hard rock"],
    "pop": ["pop", "norwegian pop", "synth-pop", "synthpop", "electropop"],
    "hip-hop": ["hip hop", "hip-hop", "rap", "norwegian hip hop"],
    "folk": ["folk", "viser", "norwegian folk", "singer-songwriter", "traditional"],
    "electronic": ["electronic", "electronica", "house", "edm", "downtempo", "ambient"],
    "metal": ["metal", "black metal", "norwegian black metal", "heavy metal", "progressive metal"],
    "jazz": ["jazz", "norwegian jazz", "nu jazz", "fusion"],
    "indie": ["indie", "indie pop", "indie rock", "dream pop"],
    "punk": ["punk", "punk rock", "post-punk", "hardcore"],
    "country": ["country", "americana", "country rock", "bluegrass"],
    "classical": ["classical", "contemporary classical", "neoclassical"],
    "dansband": ["dansband", "danseband", "schlager"],
}

LUCENE_SPECIAL_RE = re.compile(r'([+\-&|!(){}\[\]^"~*?:\\/])')
TAG_CLEAN_RE = re.compile(r"[^a-z0-9-]+")
NORM_RE = re.compile(r"[^a-z0-9æøå]+")


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def mask_secret(value: str) -> str:
    s = (value or "").strip()
    if not s:
        return ""
    if len(s) <= 8:
        return "••••••••"
    return f"{s[:4]}••••••{s[-4:]}"


def normalize_url(raw: str) -> str:
    s = (raw or "").strip()
    if not s:
        return ""
    if not s.lower().startswith(("http://", "https://")):
        s = "http://" + s
    s = s.rstrip("/")
    if s.lower().endswith("/api/v1"):
        s = s[:-7]
    return s


def normalize_match_key(text: str) -> str:
    return NORM_RE.sub("", (text or "").lower().strip())


def sanitize_lidarr_tag(tag: str) -> str:
    cleaned = TAG_CLEAN_RE.sub("-", (tag or "").lower().strip()).strip("-")
    return cleaned[:40]


def escape_lucene(value: str) -> str:
    return LUCENE_SPECIAL_RE.sub(r"\\\1", value)


def build_musicbrainz_query(
    query: str = "",
    genre: str = "",
    artist_type: str = "",
    strict_norway: bool = True,
) -> str:
    parts: List[str] = []

    if strict_norway:
        parts.append('(country:NO OR area:"Norway" OR beginarea:"Norway")')

    q = (query or "").strip()
    if q:
        escaped_phrase = escape_lucene(q)
        tokens = [t for t in re.split(r"\s+", q) if t]
        clauses = [f'artist:"{escaped_phrase}"', f'alias:"{escaped_phrase}"']
        if len(tokens) == 1:
            tok = escape_lucene(tokens[0])
            if len(tokens[0]) >= 2:
                clauses.append(f"artist:{tok}*")
                clauses.append(f"alias:{tok}*")
            else:
                clauses.append(f"artist:{tok}")
        elif tokens:
            and_artist = " AND ".join(
                f"artist:{escape_lucene(t)}*" if len(t) >= 2 else f"artist:{escape_lucene(t)}"
                for t in tokens
            )
            and_alias = " AND ".join(
                f"alias:{escape_lucene(t)}*" if len(t) >= 2 else f"alias:{escape_lucene(t)}"
                for t in tokens
            )
            clauses.append(f"({and_artist})")
            clauses.append(f"({and_alias})")
        parts.append("(" + " OR ".join(clauses) + ")")

    g = (genre or "").strip().lower()
    if g and g != "all":
        mapped = GENRE_TAG_MAP.get(g)
        if mapped:
            tag_clause = " OR ".join(f'tag:"{escape_lucene(t)}"' for t in mapped)
            parts.append(f"({tag_clause})")
        else:
            parts.append(f'tag:"{escape_lucene(g)}"')

    at = (artist_type or "").strip().lower()
    if at in ("group", "person", "orchestra", "choir"):
        parts.append(f"type:{at}")

    if not parts:
        return 'country:NO OR area:"Norway"'
    return " AND ".join(parts)


class LidarrAPIError(Exception):
    def __init__(self, status_code: int, message: str):
        super().__init__(message)
        self.status_code = status_code
        self.message = message


class MusicBrainzClient:
    """Polite MusicBrainz API v2 client with 1 req/s rate limit and TTL cache."""

    def __init__(self, base_url: str = "https://musicbrainz.org/ws/2", min_interval: float = 1.05):
        self.base_url = base_url.rstrip("/")
        self.min_interval = min_interval
        self._lock = threading.Lock()
        self._last_req = 0.0
        self._cache: Dict[Tuple[Any, ...], Tuple[float, Dict[str, Any]]] = {}
        self._cache_ttl = 300.0

    def search_norwegian_artists(
        self,
        query: str = "",
        genre: str = "",
        artist_type: str = "",
        limit: int = 25,
        offset: int = 0,
        strict_norway: bool = True,
    ) -> Dict[str, Any]:
        limit = max(1, min(50, int(limit)))
        offset = max(0, int(offset))
        cache_key = (
            query.strip().lower(),
            genre.strip().lower(),
            artist_type.strip().lower(),
            limit,
            offset,
            bool(strict_norway),
        )
        now = time.monotonic()
        with self._lock:
            cached = self._cache.get(cache_key)
            if cached and (now - cached[0]) < self._cache_ttl:
                return cached[1]

        lucene = build_musicbrainz_query(
            query=query,
            genre=genre,
            artist_type=artist_type,
            strict_norway=strict_norway,
        )
        params = urllib.parse.urlencode(
            {
                "query": lucene,
                "fmt": "json",
                "limit": str(limit),
                "offset": str(offset),
            }
        )
        url = f"{self.base_url}/artist?{params}"

        req = urllib.request.Request(
            url,
            headers={
                "User-Agent": USER_AGENT,
                "Accept": "application/json",
            },
        )
        raw = ""
        for attempt in range(3):
            with self._lock:
                elapsed = time.monotonic() - self._last_req
                if elapsed < self.min_interval:
                    time.sleep(self.min_interval - elapsed)
                self._last_req = time.monotonic()
            try:
                with urllib.request.urlopen(req, timeout=18) as resp:
                    raw = resp.read().decode("utf-8", errors="replace")
                break
            except urllib.error.HTTPError as exc:
                body = exc.read().decode("utf-8", errors="replace")[:200]
                if exc.code == 503 and attempt < 2:
                    time.sleep(1.5 + attempt)
                    continue
                if exc.code == 503:
                    raise RuntimeError("MusicBrainz is temporarily rate-limiting requests. Try again in a moment.")
                raise RuntimeError(f"MusicBrainz HTTP {exc.code}: {body or exc.reason}")
            except urllib.error.URLError as exc:
                raise RuntimeError(f"Unable to reach MusicBrainz: {exc.reason}")

        data = json.loads(raw)
        artists_out: List[Dict[str, Any]] = []
        for item in data.get("artists") or []:
            mbid = item.get("id") or ""
            name = item.get("name") or ""
            if not mbid or not name:
                continue
            life = item.get("life-span") or {}
            begin = (life.get("begin") or "")[:4]
            end = (life.get("end") or "")[:4]
            ended = bool(life.get("ended"))
            if begin and ended and end:
                years = f"{begin}–{end}"
            elif begin and ended:
                years = f"{begin}–ended"
            elif begin:
                years = f"{begin}–present"
            else:
                years = ""

            area = (item.get("area") or {}).get("name") or ""
            begin_area = (item.get("begin-area") or {}).get("name") or ""
            origin_parts = []
            if begin_area and begin_area.lower() != "norway":
                origin_parts.append(begin_area)
            if area and area not in origin_parts:
                origin_parts.append(area)
            elif not origin_parts and item.get("country"):
                origin_parts.append(item.get("country"))

            tags_raw = item.get("tags") or []
            tags_sorted = sorted(tags_raw, key=lambda t: int(t.get("count") or 0), reverse=True)
            tags = [t.get("name") for t in tags_sorted if t.get("name")][:6]

            artists_out.append(
                {
                    "mbid": mbid,
                    "name": name,
                    "sortName": item.get("sort-name") or name,
                    "type": item.get("type") or "",
                    "country": item.get("country") or "",
                    "origin": ", ".join(origin_parts) or "Norway",
                    "disambiguation": item.get("disambiguation") or "",
                    "years": years,
                    "score": int(item.get("score") or 0),
                    "tags": tags,
                }
            )

        result = {
            "count": int(data.get("count") or len(artists_out)),
            "offset": int(data.get("offset") or offset),
            "limit": limit,
            "query": query,
            "lucene": lucene,
            "artists": artists_out,
        }
        with self._lock:
            self._cache[cache_key] = (time.monotonic(), result)
            if len(self._cache) > 80:
                oldest_key = min(self._cache.items(), key=lambda kv: kv[1][0])[0]
                self._cache.pop(oldest_key, None)
        return result


class LidarrClient:
    """Thin, stdlib-only Lidarr v1 REST API client."""

    def __init__(self, base_url: str, api_key: str, timeout: float = 20.0):
        self.base_url = normalize_url(base_url)
        self.api_key = (api_key or "").strip()
        self.timeout = timeout

    def _request(
        self,
        path: str,
        method: str = "GET",
        query: Optional[Dict[str, Any]] = None,
        payload: Optional[Any] = None,
    ) -> Any:
        if not self.base_url:
            raise LidarrAPIError(400, "Lidarr URL is not configured yet.")
        if not self.api_key:
            raise LidarrAPIError(400, "Lidarr API Key is not configured yet.")

        url = f"{self.base_url}/{path.lstrip('/')}"
        if query:
            qs = urllib.parse.urlencode({k: str(v) for k, v in query.items() if v is not None})
            if qs:
                url = f"{url}?{qs}"

        headers = {
            "X-Api-Key": self.api_key,
            "Accept": "application/json",
            "User-Agent": USER_AGENT,
        }
        data_bytes: Optional[bytes] = None
        if payload is not None:
            data_bytes = json.dumps(payload).encode("utf-8")
            headers["Content-Type"] = "application/json"

        req = urllib.request.Request(url, data=data_bytes, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                raw = resp.read()
                if not raw:
                    return None
                return json.loads(raw.decode("utf-8", errors="replace"))
        except urllib.error.HTTPError as exc:
            raw = exc.read().decode("utf-8", errors="replace")
            msg = self._extract_error(raw) or str(exc.reason)
            if exc.code in (401, 403):
                msg = f"Lidarr rejected the API key (HTTP {exc.code}). Check Lidarr → Settings → General → Security."
            raise LidarrAPIError(exc.code, msg)
        except urllib.error.URLError as exc:
            raise LidarrAPIError(502, f"Cannot reach Lidarr at {self.base_url}: {exc.reason}")

    @staticmethod
    def _extract_error(raw: str) -> str:
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, list) and parsed and isinstance(parsed[0], dict):
                return str(parsed[0].get("errorMessage") or parsed[0].get("message") or raw[:200])
            if isinstance(parsed, dict):
                return str(parsed.get("message") or parsed.get("errorMessage") or raw[:200])
        except Exception:
            pass
        return (raw or "").strip()[:200]

    def system_status(self) -> Dict[str, Any]:
        return self._request("/api/v1/system/status") or {}

    def root_folders(self) -> List[Dict[str, Any]]:
        return self._request("/api/v1/rootfolder") or []

    def quality_profiles(self) -> List[Dict[str, Any]]:
        return self._request("/api/v1/qualityprofile") or []

    def metadata_profiles(self) -> List[Dict[str, Any]]:
        return self._request("/api/v1/metadataprofile") or []

    def list_tags(self) -> List[Dict[str, Any]]:
        return self._request("/api/v1/tag") or []

    def ensure_tag(self, label: str) -> Optional[int]:
        clean = sanitize_lidarr_tag(label)
        if not clean:
            return None
        for tag in self.list_tags():
            if str(tag.get("label") or "").lower() == clean:
                return int(tag["id"])
        created = self._request("/api/v1/tag", method="POST", payload={"label": clean})
        if isinstance(created, dict) and created.get("id"):
            return int(created["id"])
        return None

    def list_artists(self) -> List[Dict[str, Any]]:
        return self._request("/api/v1/artist") or []

    def lookup_artist(self, term: str) -> List[Dict[str, Any]]:
        return self._request("/api/v1/artist/lookup", query={"term": term}) or []

    def add_artist(
        self,
        lookup_obj: Dict[str, Any],
        root_folder_path: str,
        quality_profile_id: int,
        metadata_profile_id: int,
        monitor_mode: str = "all",
        search_missing: bool = True,
        tag_ids: Optional[List[int]] = None,
    ) -> Dict[str, Any]:
        payload = dict(lookup_obj)
        payload["qualityProfileId"] = int(quality_profile_id)
        payload["metadataProfileId"] = int(metadata_profile_id)
        payload["rootFolderPath"] = root_folder_path
        payload["monitored"] = True
        payload["monitorNewItems"] = "none" if monitor_mode == "none" else "all"
        if tag_ids:
            existing_tags = list(payload.get("tags") or [])
            for tid in tag_ids:
                if tid not in existing_tags:
                    existing_tags.append(tid)
            payload["tags"] = existing_tags
        payload["addOptions"] = {
            "monitor": monitor_mode,
            "searchForMissingAlbums": bool(search_missing),
        }
        return self._request("/api/v1/artist", method="POST", payload=payload) or {}

    def artist_albums(self, artist_id: int) -> List[Dict[str, Any]]:
        return (
            self._request(
                "/api/v1/album",
                query={"artistId": artist_id, "includeAllArtistAlbums": "true"},
            )
            or []
        )

    def trigger_artist_search(self, artist_id: int) -> Dict[str, Any]:
        return (
            self._request(
                "/api/v1/command",
                method="POST",
                payload={"name": "ArtistSearch", "artistId": int(artist_id)},
            )
            or {}
        )

    def trigger_artist_refresh(self, artist_id: int) -> Dict[str, Any]:
        return (
            self._request(
                "/api/v1/command",
                method="POST",
                payload={"name": "RefreshArtist", "artistId": int(artist_id)},
            )
            or {}
        )

    def trigger_album_search(self, album_id: int) -> Dict[str, Any]:
        return (
            self._request(
                "/api/v1/command",
                method="POST",
                payload={"name": "AlbumSearch", "albumIds": [int(album_id)]},
            )
            or {}
        )

    def monitor_album(self, album_id: int, monitored: bool = True) -> Any:
        return self._request(
            "/api/v1/album/monitor",
            method="PUT",
            payload={"albumIds": [int(album_id)], "monitored": bool(monitored)},
        )

    def queue(self, page_size: int = 100) -> List[Dict[str, Any]]:
        data = self._request(
            "/api/v1/queue",
            query={
                "pageSize": page_size,
                "includeUnknownArtistItems": "true",
                "includeArtist": "true",
                "includeAlbum": "true",
            },
        )
        return list((data or {}).get("records") or [])

    def history(self, page_size: int = 40) -> List[Dict[str, Any]]:
        data = self._request(
            "/api/v1/history",
            query={
                "pageSize": page_size,
                "sortKey": "date",
                "sortDirection": "descending",
                "includeArtist": "true",
                "includeAlbum": "true",
            },
        )
        return list((data or {}).get("records") or [])

    def commands(self) -> List[Dict[str, Any]]:
        return self._request("/api/v1/command") or []


class AppStore:
    """Thread-safe JSON persistence for settings and tracked Norwegian artists."""

    def __init__(self, data_dir: Path):
        self.data_dir = data_dir
        self.data_dir.mkdir(parents=True, exist_ok=True)
        self.config_path = self.data_dir / "config.json"
        self.state_path = self.data_dir / "state.json"
        self._lock = threading.RLock()
        self.config: Dict[str, Any] = self._load_config()
        self.state: Dict[str, Any] = self._load_state()

    def _default_config(self) -> Dict[str, Any]:
        env_provider = (os.environ.get("AI_PROVIDER") or "").strip().lower()
        if env_provider not in ("gemini", "openai", "ollama"):
            if os.environ.get("OPENAI_API_KEY") and not os.environ.get("GEMINI_API_KEY"):
                env_provider = "openai"
            else:
                env_provider = "gemini"
        env_ai_key = (
            os.environ.get("AI_API_KEY")
            or (os.environ.get("OPENAI_API_KEY") if env_provider == "openai" else os.environ.get("GEMINI_API_KEY"))
            or os.environ.get("GEMINI_API_KEY")
            or os.environ.get("OPENAI_API_KEY")
            or ""
        ).strip()
        env_ai_model = (os.environ.get("AI_MODEL") or AI_DEFAULT_MODELS.get(env_provider, "gemini-2.5-flash")).strip()
        env_ai_base = normalize_url(os.environ.get("AI_BASE_URL", ""))
        return {
            "lidarrUrl": normalize_url(os.environ.get("LIDARR_URL", "")),
            "lidarrApiKey": os.environ.get("LIDARR_API_KEY", "").strip(),
            "rootFolderPath": os.environ.get("LIDARR_ROOT_FOLDER", "").strip(),
            "qualityProfileId": _safe_int(os.environ.get("LIDARR_QUALITY_PROFILE_ID")),
            "metadataProfileId": _safe_int(os.environ.get("LIDARR_METADATA_PROFILE_ID")),
            "monitorMode": "all",
            "searchOnAdd": True,
            "lidarrTag": sanitize_lidarr_tag(os.environ.get("LIDARR_TAG", "norwegian")) or "norwegian",
            "echoServerUrl": normalize_url(os.environ.get("ECHO_SERVER_URL", "")),
            "echoServerPin": os.environ.get("ECHO_SERVER_PIN", "").strip(),
            "autoNudgeEcho": True,
            "aiProvider": env_provider,
            "aiModel": env_ai_model,
            "aiApiKey": env_ai_key,
            "aiBaseUrl": env_ai_base,
        }

    def _load_config(self) -> Dict[str, Any]:
        cfg = self._default_config()
        if self.config_path.exists():
            try:
                saved = json.loads(self.config_path.read_text(encoding="utf-8"))
                if isinstance(saved, dict):
                    for k, v in saved.items():
                        if v is not None:
                            cfg[k] = v
            except Exception:
                pass
        # Env vars take precedence if explicitly provided in the environment
        if os.environ.get("LIDARR_URL"):
            cfg["lidarrUrl"] = normalize_url(os.environ["LIDARR_URL"])
        if os.environ.get("LIDARR_API_KEY"):
            cfg["lidarrApiKey"] = os.environ["LIDARR_API_KEY"].strip()
        if os.environ.get("ECHO_SERVER_URL"):
            cfg["echoServerUrl"] = normalize_url(os.environ["ECHO_SERVER_URL"])
        if os.environ.get("ECHO_SERVER_PIN"):
            cfg["echoServerPin"] = os.environ["ECHO_SERVER_PIN"].strip()
        return cfg

    def _load_state(self) -> Dict[str, Any]:
        default = {"tracked": {}}
        if self.state_path.exists():
            try:
                saved = json.loads(self.state_path.read_text(encoding="utf-8"))
                if isinstance(saved, dict) and isinstance(saved.get("tracked"), dict):
                    return saved
            except Exception:
                pass
        return default

    def save_config(self) -> None:
        with self._lock:
            tmp = self.config_path.with_suffix(".tmp")
            tmp.write_text(json.dumps(self.config, indent=2), encoding="utf-8")
            try:
                os.chmod(tmp, 0o600)
            except OSError:
                pass
            tmp.replace(self.config_path)

    def save_state(self) -> None:
        with self._lock:
            tmp = self.state_path.with_suffix(".tmp")
            tmp.write_text(json.dumps(self.state, indent=2), encoding="utf-8")
            tmp.replace(self.state_path)

    def get_public_config(self) -> Dict[str, Any]:
        with self._lock:
            c = dict(self.config)
            provider = str(c.get("aiProvider") or "gemini").lower()
            if provider not in ("gemini", "openai", "ollama"):
                provider = "gemini"
            has_ai_key = bool(c.get("aiApiKey"))
            ai_configured = (provider == "ollama") or has_ai_key
            return {
                "lidarrUrl": c.get("lidarrUrl", ""),
                "hasLidarrApiKey": bool(c.get("lidarrApiKey")),
                "lidarrApiKeyMask": mask_secret(c.get("lidarrApiKey", "")),
                "rootFolderPath": c.get("rootFolderPath", ""),
                "qualityProfileId": c.get("qualityProfileId"),
                "metadataProfileId": c.get("metadataProfileId"),
                "monitorMode": c.get("monitorMode", "all"),
                "searchOnAdd": bool(c.get("searchOnAdd", True)),
                "lidarrTag": c.get("lidarrTag", "norwegian"),
                "echoServerUrl": c.get("echoServerUrl", ""),
                "hasEchoServerPin": bool(c.get("echoServerPin")),
                "echoServerPinMask": mask_secret(c.get("echoServerPin", "")),
                "autoNudgeEcho": bool(c.get("autoNudgeEcho", True)),
                "aiProvider": provider,
                "aiModel": c.get("aiModel") or AI_DEFAULT_MODELS.get(provider, "gemini-2.5-flash"),
                "hasAiApiKey": has_ai_key,
                "aiApiKeyMask": mask_secret(c.get("aiApiKey", "")),
                "aiBaseUrl": c.get("aiBaseUrl", ""),
                "aiConfigured": ai_configured,
                "configured": bool(c.get("lidarrUrl") and c.get("lidarrApiKey")),
                "dataDir": str(self.data_dir),
            }

    def update_config(self, updates: Dict[str, Any]) -> Dict[str, Any]:
        with self._lock:
            if "lidarrUrl" in updates:
                self.config["lidarrUrl"] = normalize_url(str(updates["lidarrUrl"] or ""))
            if updates.get("lidarrApiKey"):
                self.config["lidarrApiKey"] = str(updates["lidarrApiKey"]).strip()
            if updates.get("clearLidarrApiKey"):
                self.config["lidarrApiKey"] = ""
            if "rootFolderPath" in updates:
                self.config["rootFolderPath"] = str(updates["rootFolderPath"] or "").strip()
            if "qualityProfileId" in updates:
                self.config["qualityProfileId"] = _safe_int(updates["qualityProfileId"])
            if "metadataProfileId" in updates:
                self.config["metadataProfileId"] = _safe_int(updates["metadataProfileId"])
            if "monitorMode" in updates and updates["monitorMode"] in (
                "all",
                "future",
                "missing",
                "existing",
                "first",
                "latest",
                "none",
            ):
                self.config["monitorMode"] = updates["monitorMode"]
            if "searchOnAdd" in updates:
                self.config["searchOnAdd"] = bool(updates["searchOnAdd"])
            if "lidarrTag" in updates:
                self.config["lidarrTag"] = sanitize_lidarr_tag(str(updates["lidarrTag"] or ""))
            if "echoServerUrl" in updates:
                self.config["echoServerUrl"] = normalize_url(str(updates["echoServerUrl"] or ""))
            if updates.get("echoServerPin"):
                self.config["echoServerPin"] = str(updates["echoServerPin"]).strip()
            if updates.get("clearEchoServerPin"):
                self.config["echoServerPin"] = ""
            if "autoNudgeEcho" in updates:
                self.config["autoNudgeEcho"] = bool(updates["autoNudgeEcho"])
            if "aiProvider" in updates:
                p = str(updates["aiProvider"] or "gemini").strip().lower()
                if p in ("gemini", "openai", "ollama"):
                    self.config["aiProvider"] = p
            if "aiModel" in updates:
                m = str(updates["aiModel"] or "").strip()
                if m:
                    self.config["aiModel"] = m
            if updates.get("aiApiKey"):
                self.config["aiApiKey"] = str(updates["aiApiKey"]).strip()
            if updates.get("clearAiApiKey"):
                self.config["aiApiKey"] = ""
            if "aiBaseUrl" in updates:
                self.config["aiBaseUrl"] = normalize_url(str(updates["aiBaseUrl"] or ""))
            self.save_config()
            return self.get_public_config()

    def lidarr_client(self) -> LidarrClient:
        with self._lock:
            return LidarrClient(
                base_url=self.config.get("lidarrUrl", ""),
                api_key=self.config.get("lidarrApiKey", ""),
            )

    def upsert_tracked(self, entry: Dict[str, Any]) -> Dict[str, Any]:
        mbid = str(entry.get("mbid") or "").strip().lower()
        if not mbid:
            raise ValueError("Missing artist mbid")
        with self._lock:
            tracked = self.state.setdefault("tracked", {})
            existing = tracked.get(mbid, {})
            merged = {
                "mbid": mbid,
                "name": entry.get("name") or existing.get("name") or "Unknown Artist",
                "lidarrId": entry.get("lidarrId") or existing.get("lidarrId"),
                "origin": entry.get("origin") or existing.get("origin") or "Norway",
                "disambiguation": entry.get("disambiguation") or existing.get("disambiguation") or "",
                "tags": entry.get("tags") or existing.get("tags") or [],
                "rootFolderPath": entry.get("rootFolderPath") or existing.get("rootFolderPath") or "",
                "addedAt": existing.get("addedAt") or utc_now_iso(),
                "lastTrackFileCount": existing.get("lastTrackFileCount", entry.get("lastTrackFileCount", 0)),
            }
            tracked[mbid] = merged
            self.save_state()
            return merged

    def remove_tracked(self, mbid: str) -> bool:
        key = (mbid or "").strip().lower()
        with self._lock:
            tracked = self.state.setdefault("tracked", {})
            removed = tracked.pop(key, None) is not None
            if removed:
                self.save_state()
            return removed

    def list_tracked(self) -> Dict[str, Dict[str, Any]]:
        with self._lock:
            return {k: dict(v) for k, v in self.state.get("tracked", {}).items()}

    def update_last_track_count(self, mbid: str, count: int) -> None:
        key = (mbid or "").strip().lower()
        with self._lock:
            item = self.state.get("tracked", {}).get(key)
            if item is not None and item.get("lastTrackFileCount") != count:
                item["lastTrackFileCount"] = count
                self.save_state()


def _safe_int(val: Any) -> Optional[int]:
    if val is None or val == "":
        return None
    try:
        return int(val)
    except (ValueError, TypeError):
        return None


def nudge_echo_server(
    echo_url: str,
    echo_pin: str,
    artist_name: str = "",
    artist_path: str = "",
    full_scan: bool = False,
) -> Dict[str, Any]:
    base = normalize_url(echo_url)
    pin = (echo_pin or "").strip()
    if not base or not pin:
        return {"ok": False, "error": "Echo Server URL and Pairing PIN must be configured first."}

    if full_scan:
        endpoint = f"{base}/api/v2/admin/scan"
        body: Dict[str, Any] = {"sync": False}
    else:
        endpoint = f"{base}/api/v2/webhooks/lidarr"
        body = {
            "eventType": "ReleaseImport",
            "artist": {"name": artist_name, "path": artist_path},
        }

    req = urllib.request.Request(
        endpoint,
        data=json.dumps(body).encode("utf-8"),
        headers={
            "X-Echo-Token": pin,
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": USER_AGENT,
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
            return {"ok": True, "status": resp.status, "response": raw[:300]}
    except urllib.error.HTTPError as exc:
        body_txt = exc.read().decode("utf-8", errors="replace")[:200]
        return {"ok": False, "error": f"Echo Server HTTP {exc.code}: {body_txt or exc.reason}"}
    except urllib.error.URLError as exc:
        return {"ok": False, "error": f"Unable to reach Echo Server: {exc.reason}"}


class AIDiscoveryError(Exception):
    def __init__(self, message: str, status_code: int = 400):
        super().__init__(message)
        self.message = message
        self.status_code = status_code


def _recover_truncated_artist_objects(text: str) -> List[Dict[str, Any]]:
    """Recover complete JSON artist objects from a truncated LLM response like '{"artists": [{...}, {"name": "Dagny", ...'."""
    arr_start = text.find("[")
    if arr_start == -1:
        return []
    dec = json.JSONDecoder()
    idx = arr_start + 1
    n = len(text)
    recovered: List[Dict[str, Any]] = []
    while idx < n:
        ch = text[idx]
        if ch in " \t\r\n,":
            idx += 1
            continue
        if ch == "]":
            break
        if ch == "{":
            try:
                obj, end_idx = dec.raw_decode(text, idx)
                if isinstance(obj, dict) and (obj.get("name") or obj.get("artist") or obj.get("artistName")):
                    recovered.append(obj)
                idx = end_idx
                continue
            except json.JSONDecodeError:
                # Hit the truncated trailing object — stop cleanly and keep all complete objects before it
                break
        idx += 1
    return recovered


def _extract_json_payload(raw_text: str) -> Any:
    """Extract JSON array or object from raw LLM output (handles markdown fences, prose wrappers & MAX_TOKENS truncation)."""
    text = (raw_text or "").strip()
    if not text:
        raise AIDiscoveryError("AI model returned an empty response.", 502)

    # Strip ```json ... ``` fences if present (including unclosed trailing fence on truncation)
    fence = re.search(r"```(?:json)?\s*([\s\S]*?)```", text, re.IGNORECASE)
    if fence:
        text = fence.group(1).strip()
    elif text.startswith("```"):
        text = re.sub(r"^```(?:json)?\s*", "", text, flags=re.IGNORECASE).strip()

    try:
        return json.loads(text)
    except json.JSONDecodeError:
        pass

    # Fallback: locate the outermost JSON array or object
    for open_ch, close_ch in (("[", "]"), ("{", "}")):
        start = text.find(open_ch)
        end = text.rfind(close_ch)
        if start != -1 and end > start:
            try:
                return json.loads(text[start : end + 1])
            except json.JSONDecodeError:
                continue

    # Last-resort recovery for truncated JSON outputs (e.g. MAX_TOKENS cutoff mid-array)
    recovered = _recover_truncated_artist_objects(text)
    if recovered:
        return {"artists": recovered}

    raise AIDiscoveryError(f"Could not parse JSON artist list from AI response: {text[:220]}", 502)


def parse_ai_artist_suggestions(raw_text: str, max_items: int = 50) -> List[Dict[str, str]]:
    parsed = _extract_json_payload(raw_text)
    if isinstance(parsed, dict):
        items = parsed.get("artists") or parsed.get("results") or parsed.get("suggestions") or []
    elif isinstance(parsed, list):
        items = parsed
    else:
        raise AIDiscoveryError("AI model did not return a JSON list of artists.", 502)

    if not isinstance(items, list):
        raise AIDiscoveryError("AI response 'artists' field is not a list.", 502)

    out: List[Dict[str, str]] = []
    seen: set[str] = set()
    for entry in items:
        if isinstance(entry, str):
            name = entry.strip()
            obj: Dict[str, str] = {"name": name, "origin": "Norway", "genre": "", "era": "", "audience": "", "reason": ""}
        elif isinstance(entry, dict):
            name = str(entry.get("name") or entry.get("artist") or entry.get("artistName") or "").strip()
            obj = {
                "name": name,
                "origin": str(entry.get("origin") or entry.get("city") or "Norway").strip() or "Norway",
                "genre": str(entry.get("genre") or "").strip(),
                "era": str(entry.get("era") or entry.get("years") or "").strip(),
                "audience": str(entry.get("audience") or "").strip(),
                "reason": str(entry.get("reason") or entry.get("why") or entry.get("note") or "").strip(),
            }
        else:
            continue

        key = normalize_match_key(obj["name"])
        if not key or key in seen:
            continue
        seen.add(key)
        out.append(obj)
        if len(out) >= max_items:
            break
    return out


class AIDiscoveryClient:
    """Zero-dependency LLM client supporting Gemini, OpenAI/OpenAI-compatible APIs, and local Ollama."""

    def __init__(self, timeout: float = 65.0):
        self.timeout = timeout

    @staticmethod
    def _post_json(url: str, payload: Dict[str, Any], headers: Optional[Dict[str, str]] = None, timeout: float = 65.0) -> Dict[str, Any]:
        req_headers = {
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": USER_AGENT,
        }
        if headers:
            req_headers.update(headers)
        req = urllib.request.Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            headers=req_headers,
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read().decode("utf-8", errors="replace")
                return json.loads(raw) if raw.strip() else {}
        except urllib.error.HTTPError as exc:
            body = exc.read().decode("utf-8", errors="replace")
            msg = body[:300]
            try:
                err_obj = json.loads(body)
                if isinstance(err_obj, dict):
                    err_inner = err_obj.get("error")
                    if isinstance(err_inner, dict) and err_inner.get("message"):
                        msg = str(err_inner["message"])
                    elif isinstance(err_inner, str):
                        msg = err_inner
                    elif err_obj.get("message"):
                        msg = str(err_obj["message"])
            except Exception:
                pass
            raise AIDiscoveryError(f"AI API HTTP {exc.code}: {msg}", exc.code)
        except urllib.error.URLError as exc:
            raise AIDiscoveryError(f"Cannot reach AI endpoint ({url}): {exc.reason}", 502)

    def _call_chat(
        self,
        *,
        provider: str,
        model: str,
        api_key: str,
        base_url: str,
        system_prompt: str,
        user_prompt: str,
        expect_json: bool = True,
    ) -> str:
        prov = (provider or "gemini").strip().lower()
        mdl = (model or AI_DEFAULT_MODELS.get(prov, "gemini-2.5-flash")).strip()
        key = (api_key or "").strip()
        base = normalize_url(base_url)

        if prov == "gemini":
            if not key:
                raise AIDiscoveryError("Gemini API Key is not configured yet. Add it in ⚙ Settings → AI Discovery Model.")
            api_base = base or "https://generativelanguage.googleapis.com/v1beta"
            if "/models/" in api_base:
                url = f"{api_base}?key={urllib.parse.quote(key)}"
            else:
                url = f"{api_base}/models/{urllib.parse.quote(mdl)}:generateContent?key={urllib.parse.quote(key)}"

            def call_gemini(disable_thinking: bool, max_tokens: int) -> Dict[str, Any]:
                gen_cfg: Dict[str, Any] = {"temperature": 0.4, "maxOutputTokens": max_tokens}
                if expect_json:
                    gen_cfg["responseMimeType"] = "application/json"
                if disable_thinking and "2.5" in mdl and "pro" not in mdl.lower():
                    gen_cfg["thinkingConfig"] = {"thinkingBudget": 0}
                payload = {
                    "systemInstruction": {"parts": [{"text": system_prompt}]},
                    "contents": [{"role": "user", "parts": [{"text": user_prompt}]}],
                    "generationConfig": gen_cfg,
                }
                return self._post_json(url, payload, timeout=self.timeout)

            try:
                data = call_gemini(disable_thinking=True, max_tokens=16384)
            except AIDiscoveryError as exc:
                if "thinking" in exc.message.lower() or exc.status_code == 400:
                    data = call_gemini(disable_thinking=False, max_tokens=16384)
                else:
                    raise

            cands = data.get("candidates") or []
            if not cands:
                raise AIDiscoveryError("Gemini returned no candidates.", 502)
            parts = ((cands[0].get("content") or {}).get("parts") or [])
            texts = [
                str(p.get("text") or "")
                for p in parts
                if isinstance(p, dict) and p.get("text") and not p.get("thought")
            ]
            if not texts:
                texts = [str(p.get("text") or "") for p in parts if isinstance(p, dict) and p.get("text")]
            return "\n".join(texts).strip()

        if prov == "openai":
            if not key and not base:
                raise AIDiscoveryError("OpenAI API Key is not configured yet. Add it in ⚙ Settings → AI Discovery Model.")
            api_base = base or "https://api.openai.com/v1"
            if not api_base.endswith("/chat/completions"):
                url = f"{api_base}/chat/completions"
            else:
                url = api_base
            headers: Dict[str, str] = {}
            if key:
                headers["Authorization"] = f"Bearer {key}"
            payload = {
                "model": mdl,
                "temperature": 0.4,
                "messages": [
                    {"role": "system", "content": system_prompt},
                    {"role": "user", "content": user_prompt},
                ],
            }
            if expect_json and "openai.com" in url:
                payload["response_format"] = {"type": "json_object"}
            data = self._post_json(url, payload, headers=headers, timeout=self.timeout)
            choices = data.get("choices") or []
            if not choices:
                raise AIDiscoveryError("OpenAI-compatible endpoint returned no choices.", 502)
            msg = choices[0].get("message") or {}
            return str(msg.get("content") or "").strip()

        if prov == "ollama":
            api_base = base or "http://127.0.0.1:11434"
            url = f"{api_base}/api/chat" if not api_base.endswith("/api/chat") else api_base
            payload = {
                "model": mdl,
                "stream": False,
                "options": {"temperature": 0.4},
                "messages": [
                    {"role": "system", "content": system_prompt},
                    {"role": "user", "content": user_prompt},
                ],
            }
            if expect_json:
                payload["format"] = "json"
            data = self._post_json(url, payload, timeout=self.timeout)
            msg = data.get("message") or {}
            return str(msg.get("content") or "").strip()

        raise AIDiscoveryError(f"Unsupported AI provider: {prov}")

    def test_connection(self, provider: str, model: str, api_key: str, base_url: str) -> Dict[str, Any]:
        prov = (provider or "gemini").strip().lower()
        mdl = (model or AI_DEFAULT_MODELS.get(prov, "gemini-2.5-flash")).strip()
        reply = self._call_chat(
            provider=prov,
            model=mdl,
            api_key=api_key,
            base_url=base_url,
            system_prompt="Reply with JSON: {\"ok\": true, \"sample\": \"a-ha\"}",
            user_prompt="Ping test for Norwegian music discovery.",
            expect_json=True,
        )
        return {
            "ok": True,
            "provider": prov,
            "model": mdl,
            "reply": reply[:140],
        }

    def suggest_norwegian_artists(
        self,
        *,
        provider: str,
        model: str,
        api_key: str,
        base_url: str,
        criteria: str,
        count: int = 15,
        audience_focus: str = "any",
        existing_names: Optional[List[str]] = None,
        exclude_existing: bool = True,
    ) -> List[Dict[str, str]]:
        target_count = max(3, min(40, int(count)))
        # Request slightly more when filtering against existing library so we still hit target_count
        ask_count = min(45, target_count + (5 if exclude_existing and existing_names else 0))

        aud_rule = ""
        if audience_focus == "norwegian":
            aud_rule = (
                "AUDIENCE REQUIREMENT: Prioritize Norwegian artists whose primary listener audience is NORWEGIAN "
                "(domestic Norwegian fans, e.g. Vamp, DumDum Boys, Åge Aleksandersen, deLillos, Hellbillies, Karpe, CC Cowboys, Di Derre, Postgirobygget, Odd Nordstoga). "
                "AVOID global/international crossover acts whose main audience is worldwide (like Alan Walker, Kygo, a-ha, Aurora, Girl in Red) unless explicitly requested."
            )
        elif audience_focus == "international":
            aud_rule = (
                "AUDIENCE REQUIREMENT: Prioritize Norwegian artists with a large INTERNATIONAL / global listener audience "
                "(e.g. Alan Walker, Kygo, a-ha, Aurora, Röyksopp, Sigrid, Girl in Red, Susanne Sundfør, Wardruna, Dimmu Borgir)."
            )
        else:
            aud_rule = (
                "For each artist, label their primary listener audience accurately (e.g. 'Norwegian' for domestic acts like Vamp/DumDum Boys/Karpe, "
                "or 'International' for globally listened Norwegian acts like Alan Walker/Kygo/a-ha)."
            )

        existing_block = ""
        if exclude_existing and existing_names:
            sample = sorted(set(n.strip() for n in existing_names if n and n.strip()))[:250]
            if sample:
                existing_block = (
                    "\n\nARTISTS ALREADY IN USER'S LIDARR LIBRARY (DO NOT SUGGEST ANY OF THESE):\n"
                    + ", ".join(sample)
                )

        system_prompt = (
            "You are an expert curator of Norwegian music for a Lidarr music library. "
            "Your job is to recommend REAL, verified Norwegian musical artists or bands that match the user's criteria "
            "and exist in MusicBrainz/Lidarr. Never invent fake artists. "
            "Use each artist's official MusicBrainz spelling (including Norwegian characters æ, ø, å). "
            f"{aud_rule}\n"
            "Return ONLY valid JSON of the form:\n"
            '{"artists": [{"name": "Artist Name", "origin": "City, Norway", "genre": "Primary Genre", '
            '"era": "e.g. 1990s-present", "audience": "Norwegian or International", '
            '"reason": "One concise sentence explaining why they match the criteria"}]}'
        )
        user_prompt = (
            f"Find {ask_count} real Norwegian artists/bands matching these criteria:\n"
            f"{criteria.strip() or 'Essential Norwegian artists across classic and modern genres'}"
            f"{existing_block}\n\n"
            "Return strictly valid JSON with the 'artists' array."
        )

        raw = self._call_chat(
            provider=provider,
            model=model,
            api_key=api_key,
            base_url=base_url,
            system_prompt=system_prompt,
            user_prompt=user_prompt,
            expect_json=True,
        )
        suggestions = parse_ai_artist_suggestions(raw, max_items=ask_count)
        if exclude_existing and existing_names:
            existing_keys = {normalize_match_key(n) for n in existing_names if n}
            suggestions = [s for s in suggestions if normalize_match_key(s["name"]) not in existing_keys]
        return suggestions[:target_count]


WIKIPEDIA_DISAMBIG_RE = re.compile(
    r"\s*\((?:band|musikkgruppe|sanger|sangere|sanggruppe|musiker|artist|rapper|gruppe|duo|trio|popgruppe|rockeband|rockegruppe|danseband|visesanger|norsk\s+[^)]+)\)\s*$",
    re.IGNORECASE,
)
SPOTIFY_PLAYLIST_RE = re.compile(
    r"(?:open\.spotify\.com/(?:embed/)?playlist/|spotify:playlist:)([A-Za-z0-9]{10,40})"
)


def normalize_wikipedia_category(raw: str) -> str:
    s = (raw or "").strip()
    if not s:
        return ""
    if "wikipedia.org/wiki/" in s:
        s = s.split("wikipedia.org/wiki/", 1)[1]
        s = s.split("#", 1)[0].split("?", 1)[0]
    s = urllib.parse.unquote(s).replace("_", " ").strip()
    if not s:
        return ""
    if not s.lower().startswith(("kategori:", "category:")):
        s = "Kategori:" + s
    return s


def clean_wikipedia_artist_title(title: str) -> Optional[str]:
    t = (title or "").strip()
    if not t:
        return None
    low = t.lower()
    if low.startswith(("liste over ", "kategori:", "category:", "portal:", "mal:", "wikipedia:")):
        return None
    cleaned = WIKIPEDIA_DISAMBIG_RE.sub("", t).strip()
    # Also strip generic trailing parenthetical like "(musikk)" or "(NO)"
    cleaned = re.sub(r"\s*\((?:musikk|norge|norway)\)\s*$", "", cleaned, flags=re.IGNORECASE).strip()
    return cleaned or None


def extract_spotify_playlist_id(raw: str) -> Optional[str]:
    s = (raw or "").strip()
    if not s:
        return None
    m = SPOTIFY_PLAYLIST_RE.search(s)
    if m:
        return m.group(1)
    if re.fullmatch(r"[A-Za-z0-9]{16,32}", s):
        return s
    return None


class NorwegianWikipediaClient:
    """Zero-dependency Norwegian Wikipedia MediaWiki API client for music category crawling."""

    def __init__(self, api_url: str = "https://no.wikipedia.org/w/api.php", timeout: float = 15.0):
        self.api_url = api_url
        self.timeout = timeout

    def _query_members(self, cmtitle: str, cmtype: str = "page", limit: int = 500, cmcontinue: str = "") -> Dict[str, Any]:
        params = {
            "action": "query",
            "list": "categorymembers",
            "cmtitle": cmtitle,
            "cmtype": cmtype,
            "cmlimit": str(max(1, min(500, limit))),
            "format": "json",
        }
        if cmcontinue:
            params["cmcontinue"] = cmcontinue
        url = f"{self.api_url}?{urllib.parse.urlencode(params)}"
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                return json.loads(resp.read().decode("utf-8", errors="replace"))
        except urllib.error.HTTPError as exc:
            raise AIDiscoveryError(f"Wikipedia API HTTP {exc.code}: {exc.reason}", exc.code)
        except urllib.error.URLError as exc:
            raise AIDiscoveryError(f"Unable to reach no.wikipedia.org: {exc.reason}", 502)

    def fetch_category_artists(
        self,
        categories: List[str],
        *,
        include_subcats: bool = False,
        name_filter: str = "",
        max_artists: int = 100,
    ) -> List[Dict[str, str]]:
        queue: List[Tuple[str, int]] = []
        visited_cats: set[str] = set()
        for raw_cat in categories:
            norm = normalize_wikipedia_category(raw_cat)
            if norm and norm.lower() not in visited_cats:
                visited_cats.add(norm.lower())
                queue.append((norm, 0))

        filt = (name_filter or "").strip().lower()
        out: List[Dict[str, str]] = []
        seen_names: set[str] = set()
        cap = max(1, min(500, int(max_artists)))

        while queue and len(out) < cap:
            cat_title, depth = queue.pop(0)
            cmtype = "page|subcat" if (include_subcats and depth == 0) else "page"
            cmcontinue = ""
            pages_fetched = 0
            while len(out) < cap and pages_fetched < 6:
                pages_fetched += 1
                data = self._query_members(cat_title, cmtype=cmtype, limit=250, cmcontinue=cmcontinue)
                members = (data.get("query") or {}).get("categorymembers") or []
                for m in members:
                    ns = int(m.get("ns") or 0)
                    title = str(m.get("title") or "").strip()
                    if ns == 14 and include_subcats and depth == 0 and title:
                        low_cat = title.lower()
                        # Skip non-artist meta subcats like sangpedagoger/orkestre unless explicitly requested
                        if low_cat not in visited_cats and len(visited_cats) < 25:
                            visited_cats.add(low_cat)
                            queue.append((title, depth + 1))
                        continue
                    if ns != 0:
                        continue
                    cleaned = clean_wikipedia_artist_title(title)
                    if not cleaned:
                        continue
                    if filt and filt not in cleaned.lower():
                        continue
                    key = normalize_match_key(cleaned)
                    if not key or key in seen_names:
                        continue
                    seen_names.add(key)
                    cat_short = cat_title.replace("Kategori:", "").strip()
                    out.append(
                        {
                            "name": cleaned,
                            "origin": "Norway",
                            "genre": cat_short,
                            "era": "",
                            "audience": "Norwegian",
                            "reason": f"From no.wikipedia.org ({cat_short})",
                        }
                    )
                    if len(out) >= cap:
                        break
                cmcontinue = str((data.get("continue") or {}).get("cmcontinue") or "")
                if not cmcontinue:
                    break
        return out


class SpotifyPlaylistArtistClient:
    """Zero-auth Spotify public playlist artist extractor using Spotify's embed __NEXT_DATA__."""

    def __init__(self, embed_base_url: str = "https://open.spotify.com/embed/playlist", timeout: float = 15.0):
        self.embed_base_url = embed_base_url.rstrip("/")
        self.timeout = timeout

    def fetch_playlist_artists(self, playlist_url: str, max_artists: int = 150) -> Dict[str, Any]:
        pid = extract_spotify_playlist_id(playlist_url)
        if not pid:
            raise AIDiscoveryError("Invalid Spotify playlist URL. Paste a link like https://open.spotify.com/playlist/...")
        url = f"{self.embed_base_url}/{pid}"
        req = urllib.request.Request(
            url,
            headers={
                "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36",
                "Accept": "text/html,application/xhtml+xml",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                html_text = resp.read().decode("utf-8", errors="replace")
        except urllib.error.HTTPError as exc:
            raise AIDiscoveryError(f"Spotify playlist HTTP {exc.code}: {exc.reason}", exc.code)
        except urllib.error.URLError as exc:
            raise AIDiscoveryError(f"Unable to reach Spotify: {exc.reason}", 502)

        m = re.search(r'<script[^>]*id="__NEXT_DATA__"[^>]*>(.*?)</script>', html_text, re.S)
        if not m:
            raise AIDiscoveryError("Could not read track list from Spotify playlist (make sure the playlist is public).", 502)
        try:
            data = json.loads(m.group(1))
            entity = data["props"]["pageProps"]["state"]["data"]["entity"]
        except Exception:
            raise AIDiscoveryError("Unexpected Spotify embed payload structure.", 502)

        playlist_name = str(entity.get("name") or entity.get("title") or f"Spotify Playlist {pid}").strip()
        track_list = entity.get("trackList") or []
        out: List[Dict[str, str]] = []
        seen: set[str] = set()
        cap = max(1, min(300, int(max_artists)))

        for tr in track_list:
            subtitle = str(tr.get("subtitle") or "").strip()
            title = str(tr.get("title") or "").strip()
            if not subtitle:
                continue
            # Spotify embed separates multiple artists with ", " (preserves band names with "&" like "Pil & Bue")
            for raw_artist in subtitle.split(","):
                name = raw_artist.strip()
                key = normalize_match_key(name)
                if not key or key in seen:
                    continue
                seen.add(key)
                out.append(
                    {
                        "name": name,
                        "origin": "Norway",
                        "genre": "",
                        "era": "",
                        "audience": "",
                        "reason": f'From Spotify "{playlist_name}"' + (f' (e.g. "{title}")' if title else ""),
                    }
                )
                if len(out) >= cap:
                    break
            if len(out) >= cap:
                break

        return {
            "playlistId": pid,
            "playlistName": playlist_name,
            "trackCount": len(track_list),
            "artists": out,
        }


WEB_PAGE_TYPO_FIXES: Dict[str, str] = {
    "motorpsyhco": "Motorpsycho",
    "aha": "a-ha",
    "dum dum boys": "DumDum Boys",
    "big bang": "Bigbang",
}


class WebPageArtistClient:
    """Zero-dependency HTML article/chart artist list extractor (works on NRK lists, blogs, etc.)."""

    def __init__(self, timeout: float = 15.0):
        self.timeout = timeout

    @staticmethod
    def extract_clean_lines(html_text: str) -> Tuple[str, List[str]]:
        title_m = re.search(r"<title[^>]*>(.*?)</title>", html_text, re.S | re.I)
        page_title = re.sub(r"\s+", " ", html.unescape(title_m.group(1))).strip() if title_m else "Web Article"

        # Prefer <article> or <main> if present to avoid site navigation noise
        art_m = re.search(r"<article\b[^>]*>([\s\S]*?)</article>", html_text, re.I)
        body = art_m.group(1) if art_m else html_text
        body = re.sub(r"<(?:script|style|noscript|svg|nav|header|footer|aside)\b[^>]*>[\s\S]*?</(?:script|style|noscript|svg|nav|header|footer|aside)>", " ", body, flags=re.I)
        body = re.sub(r"<(?:br|p|div|li|h[1-6]|tr)[^>]*>", "\n", body, flags=re.I)
        text = html.unescape(re.sub(r"<[^>]+>", "", body))
        lines = [re.sub(r"\s+", " ", ln).strip() for ln in text.splitlines()]
        lines = [ln for ln in lines if ln]
        return page_title, lines

    @staticmethod
    def parse_ranked_artists_from_lines(lines: List[str], page_title: str = "Web Article", max_artists: int = 150) -> List[Dict[str, str]]:
        # Extract numbered/ranked list entries like "1 Dum Dum Boys", "13. Vamp", "34) Hellbillies"
        ranked_re = re.compile(r"^(\d{1,3})(?:[\.\):]\s*|\s+)(.+)$")
        stop_headings = ("vinnere av", "relaterte saker", "les også", "kommentarer", "deling", "publisert")
        out: List[Dict[str, str]] = []
        seen: set[str] = set()
        started = False
        cap = max(1, min(250, int(max_artists)))

        for ln in lines:
            low = ln.lower()
            if started and any(low.startswith(s) for s in stop_headings):
                break
            m = ranked_re.match(ln)
            if not m:
                continue
            rank = int(m.group(1))
            if rank <= 0 or rank > 500:
                continue
            raw_name = m.group(2).strip(" -–—·:;,")
            if not raw_name or len(raw_name) > 75:
                continue
            # Skip date/time or sentence-like lines (e.g. "12. mai 2024", "10 timer siden")
            if re.match(r"^(?:jan|feb|mar|apr|mai|jun|jul|aug|sep|okt|nov|des|timer|minutter|dager|år)\b", raw_name, re.I):
                continue
            if raw_name.count(" ") >= 7:
                continue
            started = True
            fixed = WEB_PAGE_TYPO_FIXES.get(raw_name.lower(), raw_name)
            key = normalize_match_key(fixed)
            if not key or key in seen:
                continue
            seen.add(key)
            out.append(
                {
                    "name": fixed,
                    "origin": "Norway",
                    "genre": "",
                    "era": "",
                    "audience": "Norwegian",
                    "reason": f"#{rank} on {page_title}",
                }
            )
            if len(out) >= cap:
                break
        return out

    @staticmethod
    def parse_snl_taxonomy_html(html_text: str, page_title: str = "Store norske leksikon", max_artists: int = 250) -> List[Dict[str, str]]:
        # SNL taxonomy pages list encyclopedic entries as <a href="https://snl.no/Slug">Label</a>
        # where person names are often formatted "Last, First" (e.g. "Aleksandersen, Åge")
        skip_prefixes = ("/users/", "/.taxonomy/", "/.search", "/om-", "/om_", "/kontakt", "/personvern", "/hjelp")
        skip_labels = {"logg inn", "hele artikkelen", "norsk pop og rock", "populærmusikk", "pop og rock", "musikk", "kunst og estetikk", "forfattere", "redaksjon"}
        link_re = re.compile(r'<a[^>]+href="(https://snl\.no/[^"#?]+|/[^"#?]+)"[^>]*>(.*?)</a>', re.S | re.I)

        out: List[Dict[str, str]] = []
        seen: set[str] = set()
        cap = max(1, min(400, int(max_artists)))

        for href, raw_label in link_re.findall(html_text):
            path = urllib.parse.urlparse(href).path
            if not path or path == "/" or any(path.lower().startswith(p) for p in skip_prefixes):
                continue
            if "/" in path.strip("/"):
                continue
            label = re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", "", raw_label))).strip()
            if not label or len(label) > 75 or label.lower() in skip_labels:
                continue
            if label.lower().startswith(("se også", "les mer", "kategori", "liste over")):
                continue
            # Clean trailing disambiguation like "Alex (sanger)" or "Vamp (musikkgruppe)"
            cleaned = clean_wikipedia_artist_title(label) or label
            # Flip "Last, First" -> "First Last" when there is a single comma and no "og"/"&"
            if cleaned.count(",") == 1 and "&" not in cleaned:
                last_part, first_part = [p.strip() for p in cleaned.split(",", 1)]
                if last_part and first_part and len(first_part.split()) <= 3 and len(last_part.split()) <= 2:
                    cleaned = f"{first_part} {last_part}"
            key = normalize_match_key(cleaned)
            if not key or key in seen:
                continue
            seen.add(key)
            out.append(
                {
                    "name": cleaned,
                    "origin": "Norway",
                    "genre": "Norsk pop og rock",
                    "era": "",
                    "audience": "Norwegian",
                    "reason": f"From {page_title} (snl.no)",
                }
            )
            if len(out) >= cap:
                break
        return out

    @staticmethod
    def parse_bold_lead_artists_html(html_text: str, page_title: str = "Web Article", max_artists: int = 150) -> List[Dict[str, str]]:
        """Extract artists formatted as bold paragraph/list lead-ins like '<p><strong>Röyksopp.</strong> ...'."""
        art_m = re.search(r"<article\b[^>]*>([\s\S]*?)</article>", html_text, re.I)
        body = art_m.group(1) if art_m else html_text
        # Walk <h2> headings (for genre context) and <p>/<li> leading <strong>/<b> tags
        token_re = re.compile(
            r"<h2[^>]*>(.*?)</h2>|<(?:p|li)[^>]*>\s*<(?:strong|b)[^>]*>(.*?)</(?:strong|b)>",
            re.S | re.I,
        )
        skip_exact = {"note", "update", "selection", "not", "edit", "conclusion", "summary", "contents", "sources"}
        out: List[Dict[str, str]] = []
        seen: set[str] = set()
        current_section = ""
        cap = max(1, min(250, int(max_artists)))

        for h2_raw, bold_raw in token_re.findall(body):
            if h2_raw:
                sec = re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", "", h2_raw))).strip()
                if sec and len(sec) < 60:
                    current_section = sec
                continue
            if not bold_raw:
                continue
            label = re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", "", bold_raw))).strip()
            label = label.rstrip(".:;–—- ").strip()
            if not label or len(label) < 2 or len(label) > 55:
                continue
            if label.lower() in skip_exact or label.count(" ") >= 5:
                continue
            if label.lower().startswith(("a note ", "read more", "related ", "click here", "about ")):
                continue
            fixed = WEB_PAGE_TYPO_FIXES.get(label.lower(), label)
            key = normalize_match_key(fixed)
            if not key or key in seen:
                continue
            seen.add(key)
            out.append(
                {
                    "name": fixed,
                    "origin": "Norway",
                    "genre": current_section,
                    "era": "",
                    "audience": "",
                    "reason": f"Featured on {page_title}" + (f" ({current_section})" if current_section else ""),
                }
            )
            if len(out) >= cap:
                break
        return out

    def fetch_artists(
        self,
        page_url: str,
        *,
        ai_client: Optional[AIDiscoveryClient] = None,
        ai_cfg: Optional[Dict[str, Any]] = None,
        max_artists: int = 120,
    ) -> Dict[str, Any]:
        url = normalize_url(page_url)
        if not url:
            raise AIDiscoveryError("Paste a valid public web page URL (e.g. NRK or SNL URL).")
        req = urllib.request.Request(
            url,
            headers={
                "User-Agent": USER_AGENT,
                "Accept": "text/html,application/xhtml+xml",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                html_text = resp.read().decode("utf-8", errors="replace")
        except urllib.error.HTTPError as exc:
            if exc.code == 403:
                raise AIDiscoveryError(
                    f"This website blocked automated requests (HTTP 403). Open it in your browser, copy the artist list, and paste it into '📋 Paste Artist Names' below.",
                    403,
                )
            raise AIDiscoveryError(f"Web page HTTP {exc.code}: {exc.reason}", exc.code)
        except urllib.error.URLError as exc:
            raise AIDiscoveryError(f"Unable to reach {url}: {exc.reason}", 502)

        page_title, lines = self.extract_clean_lines(html_text)
        artists: List[Dict[str, str]] = []
        parsed_host = urllib.parse.urlparse(url).netloc.lower()
        if "snl.no" in parsed_host and "/.taxonomy/" in url.lower():
            artists = self.parse_snl_taxonomy_html(html_text, page_title=page_title, max_artists=max_artists)
        if not artists:
            artists = self.parse_ranked_artists_from_lines(lines, page_title=page_title, max_artists=max_artists)
        if len(artists) < 3:
            bold_hits = self.parse_bold_lead_artists_html(html_text, page_title=page_title, max_artists=max_artists)
            if len(bold_hits) > len(artists):
                artists = bold_hits

        # If ranked parser found fewer than 3 artists AND an AI model is configured, ask the AI model to extract artists from the article text
        if len(artists) < 3 and ai_client and ai_cfg:
            prov = str(ai_cfg.get("aiProvider") or "gemini").lower()
            has_ai = (prov == "ollama") or bool(ai_cfg.get("aiApiKey"))
            if has_ai:
                excerpt = "\n".join(lines)[:14000]
                raw = ai_client._call_chat(
                    provider=prov,
                    model=str(ai_cfg.get("aiModel") or AI_DEFAULT_MODELS.get(prov, "gemini-2.5-flash")),
                    api_key=str(ai_cfg.get("aiApiKey") or ""),
                    base_url=str(ai_cfg.get("aiBaseUrl") or ""),
                    system_prompt=(
                        "Extract all real musical artists/bands mentioned in the article text below. "
                        "Fix obvious spelling typos (e.g. 'Motorpsyhco' -> 'Motorpsycho', 'Aha' -> 'a-ha'). "
                        'Return ONLY JSON: {"artists": [{"name": "Artist Name", "origin": "Norway", "genre": "", "audience": "Norwegian", "reason": "Mentioned in article"}]}'
                    ),
                    user_prompt=f"Article title: {page_title}\n\n{excerpt}",
                    expect_json=True,
                )
                artists = parse_ai_artist_suggestions(raw, max_items=max_artists)

        if not artists:
            raise AIDiscoveryError(
                "Could not automatically detect a numbered artist list on this page. Configure an AI Model in ⚙ Settings to extract artists from any article, or copy & paste the names below.",
                422,
            )

        return {
            "pageTitle": page_title,
            "url": url,
            "artists": artists,
        }


class NorwegianLidarrService:
    """Core application service coordinating MusicBrainz, Lidarr, AI Discovery, Wikipedia, Spotify, Web Articles, and Echo Server."""

    def __init__(
        self,
        store: AppStore,
        mb_client: Optional[MusicBrainzClient] = None,
        ai_client: Optional[AIDiscoveryClient] = None,
        wiki_client: Optional[NorwegianWikipediaClient] = None,
        spotify_client: Optional[SpotifyPlaylistArtistClient] = None,
        webpage_client: Optional[WebPageArtistClient] = None,
    ):
        self.store = store
        self.mb = mb_client or MusicBrainzClient()
        self.ai = ai_client or AIDiscoveryClient()
        self.wiki = wiki_client or NorwegianWikipediaClient()
        self.spotify = spotify_client or SpotifyPlaylistArtistClient()
        self.webpage = webpage_client or WebPageArtistClient()
        self._artists_cache_lock = threading.Lock()
        self._artists_cache_ts = 0.0
        self._artists_cache: List[Dict[str, Any]] = []
        self._echo_nudges: List[Dict[str, Any]] = []
        self._ai_jobs_lock = threading.Lock()
        self._ai_jobs: Dict[str, Dict[str, Any]] = {}

    def _get_lidarr_artists_cached(self, max_age: float = 5.0) -> Tuple[List[Dict[str, Any]], Optional[str]]:
        cfg = self.store.get_public_config()
        if not cfg["configured"]:
            return [], None
        now = time.monotonic()
        with self._artists_cache_lock:
            if self._artists_cache and (now - self._artists_cache_ts) < max_age:
                return list(self._artists_cache), None
        try:
            artists = self.store.lidarr_client().list_artists()
            with self._artists_cache_lock:
                self._artists_cache = artists
                self._artists_cache_ts = time.monotonic()
            return artists, None
        except LidarrAPIError as exc:
            return [], exc.message

    def invalidate_lidarr_cache(self) -> None:
        with self._artists_cache_lock:
            self._artists_cache_ts = 0.0

    def test_lidarr(self) -> Dict[str, Any]:
        client = self.store.lidarr_client()
        status = client.system_status()
        root_folders = client.root_folders()
        quality_profiles = client.quality_profiles()
        metadata_profiles = client.metadata_profiles()
        tags = client.list_tags()

        # Auto-fill sensible defaults if not set yet so new artists go into the same music library!
        updates: Dict[str, Any] = {}
        cfg = self.store.get_public_config()
        if not cfg.get("rootFolderPath") and root_folders:
            updates["rootFolderPath"] = root_folders[0].get("path", "")
        if not cfg.get("qualityProfileId") and quality_profiles:
            updates["qualityProfileId"] = quality_profiles[0].get("id")
        if not cfg.get("metadataProfileId") and metadata_profiles:
            updates["metadataProfileId"] = metadata_profiles[0].get("id")
        if updates:
            cfg = self.store.update_config(updates)

        return {
            "ok": True,
            "appName": status.get("appName") or "Lidarr",
            "version": status.get("version") or "",
            "instanceName": status.get("instanceName") or "Lidarr",
            "rootFolders": [
                {
                    "id": rf.get("id"),
                    "path": rf.get("path"),
                    "freeSpace": rf.get("freeSpace"),
                }
                for rf in root_folders
            ],
            "qualityProfiles": [
                {"id": qp.get("id"), "name": qp.get("name")} for qp in quality_profiles
            ],
            "metadataProfiles": [
                {"id": mp.get("id"), "name": mp.get("name")} for mp in metadata_profiles
            ],
            "tags": [{"id": t.get("id"), "label": t.get("label")} for t in tags],
            "config": cfg,
        }

    def search_artists(
        self,
        query: str = "",
        genre: str = "",
        artist_type: str = "",
        limit: int = 25,
        offset: int = 0,
        strict_norway: bool = True,
    ) -> Dict[str, Any]:
        mb_res = self.mb.search_norwegian_artists(
            query=query,
            genre=genre,
            artist_type=artist_type,
            limit=limit,
            offset=offset,
            strict_norway=strict_norway,
        )
        lidarr_artists, lidarr_err = self._get_lidarr_artists_cached(max_age=8.0)
        by_mbid: Dict[str, Dict[str, Any]] = {}
        by_name: Dict[str, Dict[str, Any]] = {}
        for la in lidarr_artists:
            fid = str(la.get("foreignArtistId") or "").strip().lower()
            if fid:
                by_mbid[fid] = la
            nm = normalize_match_key(la.get("artistName") or "")
            if nm and nm not in by_name:
                by_name[nm] = la

        tracked = self.store.list_tracked()
        enriched: List[Dict[str, Any]] = []
        for art in mb_res["artists"]:
            mbid_low = art["mbid"].lower()
            match = by_mbid.get(mbid_low) or by_name.get(normalize_match_key(art["name"]))
            stats = (match or {}).get("statistics") or {}
            track_files = int(stats.get("trackFileCount") or 0)
            track_count = int(stats.get("trackCount") or stats.get("totalTrackCount") or 0)
            pct = float(stats.get("percentOfTracks") or (100.0 * track_files / track_count if track_count > 0 else 0.0))
            enriched.append(
                {
                    **art,
                    "inLidarr": match is not None,
                    "lidarrId": match.get("id") if match else None,
                    "monitored": bool(match.get("monitored")) if match else False,
                    "albumCount": int(stats.get("albumCount") or 0),
                    "trackFileCount": track_files,
                    "trackCount": track_count,
                    "percentOfTracks": round(pct, 1),
                    "rootFolderPath": (match or {}).get("rootFolderPath") or "",
                    "isTracked": mbid_low in tracked,
                }
            )

        return {
            **mb_res,
            "artists": enriched,
            "lidarrError": lidarr_err,
        }

    def add_artist_to_lidarr(
        self,
        mbid: str,
        name: str = "",
        origin: str = "Norway",
        disambiguation: str = "",
        tags: Optional[List[str]] = None,
        monitor_mode: Optional[str] = None,
        search_missing: Optional[bool] = None,
    ) -> Dict[str, Any]:
        cfg = self.store.config
        root_folder = (cfg.get("rootFolderPath") or "").strip()
        q_id = cfg.get("qualityProfileId")
        m_id = cfg.get("metadataProfileId")
        if not root_folder or not q_id or not m_id:
            # Attempt auto-discovery once from Lidarr if missing
            bundle = self.test_lidarr()
            cfg = self.store.config
            root_folder = (cfg.get("rootFolderPath") or "").strip()
            q_id = cfg.get("qualityProfileId")
            m_id = cfg.get("metadataProfileId")
            if not root_folder or not q_id or not m_id:
                raise LidarrAPIError(
                    400,
                    "Select a Lidarr Root Folder, Quality Profile, and Metadata Profile in Settings first.",
                )

        eff_monitor = monitor_mode or cfg.get("monitorMode") or "all"
        eff_search = cfg.get("searchOnAdd", True) if search_missing is None else bool(search_missing)
        client = self.store.lidarr_client()

        mbid_clean = (mbid or "").strip().lower()
        # 1. Check if artist is already in Lidarr
        existing_artists = client.list_artists()
        existing = next(
            (a for a in existing_artists if str(a.get("foreignArtistId") or "").strip().lower() == mbid_clean),
            None,
        )
        if existing:
            artist_id = int(existing["id"])
            if eff_search:
                try:
                    client.trigger_artist_search(artist_id)
                except LidarrAPIError:
                    pass
            stats = existing.get("statistics") or {}
            tracked = self.store.upsert_tracked(
                {
                    "mbid": mbid_clean,
                    "name": existing.get("artistName") or name,
                    "lidarrId": artist_id,
                    "origin": origin,
                    "disambiguation": disambiguation,
                    "tags": tags or [],
                    "rootFolderPath": existing.get("rootFolderPath") or root_folder,
                    "lastTrackFileCount": int(stats.get("trackFileCount") or 0),
                }
            )
            self.invalidate_lidarr_cache()
            return {
                "ok": True,
                "status": "already_in_lidarr",
                "message": f"{tracked['name']} is already in Lidarr" + (" — search triggered" if eff_search else ""),
                "lidarrId": artist_id,
                "tracked": tracked,
            }

        # 2. Look up exact MusicBrainz artist payload in Lidarr
        lookup_results = client.lookup_artist(f"lidarr:{mbid_clean}") if mbid_clean else []
        chosen = next(
            (a for a in lookup_results if str(a.get("foreignArtistId") or "").strip().lower() == mbid_clean),
            lookup_results[0] if lookup_results else None,
        )
        if not chosen and name:
            by_name = client.lookup_artist(name)
            chosen = next(
                (a for a in by_name if str(a.get("foreignArtistId") or "").strip().lower() == mbid_clean),
                None,
            ) or next(
                (a for a in by_name if normalize_match_key(a.get("artistName") or "") == normalize_match_key(name)),
                by_name[0] if by_name else None,
            )

        if not chosen:
            raise LidarrAPIError(
                404,
                f"Lidarr metadata server could not resolve '{name or mbid_clean}' (MBID {mbid_clean}).",
            )

        # If lookup indicates it already exists in Lidarr
        if int(chosen.get("id") or 0) > 0:
            artist_id = int(chosen["id"])
            if eff_search:
                try:
                    client.trigger_artist_search(artist_id)
                except LidarrAPIError:
                    pass
            tracked = self.store.upsert_tracked(
                {
                    "mbid": str(chosen.get("foreignArtistId") or mbid_clean).lower(),
                    "name": chosen.get("artistName") or name,
                    "lidarrId": artist_id,
                    "origin": origin,
                    "disambiguation": disambiguation,
                    "tags": tags or [],
                    "rootFolderPath": chosen.get("rootFolderPath") or root_folder,
                }
            )
            self.invalidate_lidarr_cache()
            return {
                "ok": True,
                "status": "already_in_lidarr",
                "message": f"{tracked['name']} is already in Lidarr",
                "lidarrId": artist_id,
                "tracked": tracked,
            }

        # 3. Optional tag (e.g. "norwegian")
        tag_ids: List[int] = []
        tag_label = sanitize_lidarr_tag(cfg.get("lidarrTag", ""))
        if tag_label:
            try:
                tid = client.ensure_tag(tag_label)
                if tid:
                    tag_ids.append(tid)
            except LidarrAPIError:
                pass

        # 4. POST /api/v1/artist into the same music library root folder
        created = client.add_artist(
            lookup_obj=chosen,
            root_folder_path=root_folder,
            quality_profile_id=int(q_id),
            metadata_profile_id=int(m_id),
            monitor_mode=eff_monitor,
            search_missing=eff_search,
            tag_ids=tag_ids,
        )
        artist_id = int(created.get("id") or 0) or None
        tracked = self.store.upsert_tracked(
            {
                "mbid": str(created.get("foreignArtistId") or mbid_clean).lower(),
                "name": created.get("artistName") or chosen.get("artistName") or name,
                "lidarrId": artist_id,
                "origin": origin,
                "disambiguation": disambiguation,
                "tags": tags or [],
                "rootFolderPath": created.get("rootFolderPath") or root_folder,
                "lastTrackFileCount": 0,
            }
        )
        self.invalidate_lidarr_cache()
        return {
            "ok": True,
            "status": "added",
            "message": f"Added {tracked['name']} to Lidarr ({root_folder})",
            "lidarrId": artist_id,
            "tracked": tracked,
        }

    def sync_tagged_from_lidarr(self) -> Dict[str, Any]:
        client = self.store.lidarr_client()
        tag_label = sanitize_lidarr_tag(self.store.config.get("lidarrTag", "norwegian"))
        if not tag_label:
            return {"ok": True, "imported": 0, "message": "No Lidarr tag configured"}
        tags = client.list_tags()
        tag_obj = next((t for t in tags if str(t.get("label") or "").lower() == tag_label), None)
        if not tag_obj:
            return {"ok": True, "imported": 0, "message": f"No artists in Lidarr have tag '{tag_label}' yet"}
        tag_id = int(tag_obj["id"])
        artists = client.list_artists()
        imported = 0
        for art in artists:
            if tag_id in (art.get("tags") or []):
                mbid = str(art.get("foreignArtistId") or "").strip().lower()
                if not mbid:
                    continue
                stats = art.get("statistics") or {}
                self.store.upsert_tracked(
                    {
                        "mbid": mbid,
                        "name": art.get("artistName") or "Unknown",
                        "lidarrId": art.get("id"),
                        "origin": "Norway",
                        "rootFolderPath": art.get("rootFolderPath") or "",
                        "lastTrackFileCount": int(stats.get("trackFileCount") or 0),
                    }
                )
                imported += 1
        return {
            "ok": True,
            "imported": imported,
            "message": f"Synced {imported} '{tag_label}'-tagged artist(s) from Lidarr",
        }

    def monitor_snapshot(self) -> Dict[str, Any]:
        cfg_pub = self.store.get_public_config()
        tracked_map = self.store.list_tracked()
        if not cfg_pub["configured"]:
            return {
                "configured": False,
                "connected": False,
                "error": "Configure Lidarr URL and API Key in Settings to start.",
                "summary": {
                    "trackedCount": len(tracked_map),
                    "activeDownloads": 0,
                    "completedArtists": 0,
                    "totalTrackFiles": 0,
                    "totalTracks": 0,
                    "overallPercent": 0.0,
                },
                "artists": [],
                "queue": [],
                "history": [],
                "commands": [],
                "echoNudges": list(self._echo_nudges),
            }

        client = self.store.lidarr_client()
        try:
            lidarr_artists = client.list_artists()
            queue_records = client.queue(page_size=100)
            history_records = client.history(page_size=40)
            commands_raw = client.commands()
        except LidarrAPIError as exc:
            return {
                "configured": True,
                "connected": False,
                "error": exc.message,
                "summary": {
                    "trackedCount": len(tracked_map),
                    "activeDownloads": 0,
                    "completedArtists": 0,
                    "totalTrackFiles": 0,
                    "totalTracks": 0,
                    "overallPercent": 0.0,
                },
                "artists": [],
                "queue": [],
                "history": [],
                "commands": [],
                "echoNudges": list(self._echo_nudges),
            }

        with self._artists_cache_lock:
            self._artists_cache = lidarr_artists
            self._artists_cache_ts = time.monotonic()

        by_mbid = {
            str(a.get("foreignArtistId") or "").strip().lower(): a
            for a in lidarr_artists
            if a.get("foreignArtistId")
        }
        by_id = {int(a["id"]): a for a in lidarr_artists if a.get("id")}

        # Active commands
        active_commands: List[Dict[str, Any]] = []
        cmd_artist_ids: Dict[int, str] = {}
        for cmd in commands_raw:
            st = str(cmd.get("status") or "").lower()
            if st not in ("queued", "started"):
                continue
            body = cmd.get("body") or {}
            cname = cmd.get("name") or cmd.get("commandName") or "Task"
            aid = body.get("artistId")
            if aid:
                cmd_artist_ids[int(aid)] = cname
            active_commands.append(
                {
                    "id": cmd.get("id"),
                    "name": cname,
                    "status": st,
                    "message": cmd.get("message") or "",
                    "artistId": aid,
                    "started": cmd.get("started") or cmd.get("queued") or "",
                }
            )

        # Normalize queue items
        queue_out: List[Dict[str, Any]] = []
        queue_by_artist_id: Dict[int, List[Dict[str, Any]]] = {}
        for q in queue_records:
            size = float(q.get("size") or 0)
            sizeleft = float(q.get("sizeleft") or 0)
            pct = max(0.0, min(100.0, (1.0 - (sizeleft / size)) * 100.0)) if size > 0 else 0.0
            artist_obj = q.get("artist") or {}
            album_obj = q.get("album") or {}
            aid = q.get("artistId") or artist_obj.get("id")
            quality = ((q.get("quality") or {}).get("quality") or {}).get("name") or ""
            messages: List[str] = []
            for sm in q.get("statusMessages") or []:
                if isinstance(sm, dict):
                    if sm.get("messages"):
                        messages.extend([str(m) for m in sm["messages"] if m])
                    elif sm.get("title"):
                        messages.append(str(sm["title"]))
            item = {
                "id": q.get("id"),
                "artistId": aid,
                "albumId": q.get("albumId") or album_obj.get("id"),
                "artistName": artist_obj.get("artistName") or "",
                "albumTitle": album_obj.get("title") or q.get("title") or "",
                "title": q.get("title") or "",
                "status": str(q.get("status") or "queued"),
                "trackedDownloadStatus": str(q.get("trackedDownloadStatus") or ""),
                "trackedDownloadState": str(q.get("trackedDownloadState") or ""),
                "phase": _queue_phase(q, messages),
                "size": size,
                "sizeleft": sizeleft,
                "progress": round(pct, 1),
                "timeleft": q.get("timeleft") or "",
                "downloadClient": q.get("downloadClient") or "",
                "protocol": q.get("protocol") or "",
                "quality": quality,
                "diagnostic": q.get("errorMessage") or (messages[0] if messages else ""),
            }
            queue_out.append(item)
            if aid:
                queue_by_artist_id.setdefault(int(aid), []).append(item)

        # Normalize history
        history_out: List[Dict[str, Any]] = []
        history_by_artist_id: Dict[int, List[Dict[str, Any]]] = {}
        for h in history_records:
            artist_obj = h.get("artist") or {}
            album_obj = h.get("album") or {}
            aid = h.get("artistId") or artist_obj.get("id")
            quality = ((h.get("quality") or {}).get("quality") or {}).get("name") or ""
            ev = {
                "id": h.get("id"),
                "artistId": aid,
                "albumId": h.get("albumId") or album_obj.get("id"),
                "artistName": artist_obj.get("artistName") or "",
                "albumTitle": album_obj.get("title") or h.get("sourceTitle") or "",
                "sourceTitle": h.get("sourceTitle") or "",
                "eventType": str(h.get("eventType") or ""),
                "quality": quality,
                "date": h.get("date") or "",
            }
            history_out.append(ev)
            if aid:
                history_by_artist_id.setdefault(int(aid), []).append(ev)

        # Reconcile tracked artists
        artists_out: List[Dict[str, Any]] = []
        total_track_files = 0
        total_tracks = 0
        completed_artists = 0

        now_dt = datetime.now(timezone.utc)
        echo_url = self.store.config.get("echoServerUrl", "")
        echo_pin = self.store.config.get("echoServerPin", "")
        auto_nudge = bool(self.store.config.get("autoNudgeEcho", True))

        for mbid, meta in tracked_map.items():
            la = by_mbid.get(mbid)
            if not la and meta.get("lidarrId"):
                la = by_id.get(int(meta["lidarrId"]))

            lidarr_id = int(la["id"]) if la and la.get("id") else meta.get("lidarrId")
            stats = (la or {}).get("statistics") or {}
            album_count = int(stats.get("albumCount") or 0)
            track_files = int(stats.get("trackFileCount") or 0)
            track_count = int(stats.get("trackCount") or stats.get("totalTrackCount") or 0)
            size_on_disk = int(stats.get("sizeOnDisk") or 0)
            pct_tracks = float(
                stats.get("percentOfTracks")
                or (100.0 * track_files / track_count if track_count > 0 else 0.0)
            )

            # Auto-nudge Echo Server when new tracks are imported into the library
            prev_files = int(meta.get("lastTrackFileCount") or 0)
            if la and track_files > prev_files:
                self.store.update_last_track_count(mbid, track_files)
                if auto_nudge and echo_url and echo_pin:
                    artist_name = la.get("artistName") or meta.get("name") or ""
                    artist_path = la.get("path") or ""
                    res = nudge_echo_server(
                        echo_url, echo_pin, artist_name=artist_name, artist_path=artist_path
                    )
                    self._echo_nudges.insert(
                        0,
                        {
                            "timestamp": utc_now_iso(),
                            "artistName": artist_name,
                            "deltaTracks": track_files - prev_files,
                            "ok": res.get("ok", False),
                            "detail": res.get("error") or "Targeted Echo library scan triggered",
                        },
                    )
                    self._echo_nudges = self._echo_nudges[:20]

            a_queue = queue_by_artist_id.get(int(lidarr_id), []) if lidarr_id else []
            a_hist = history_by_artist_id.get(int(lidarr_id), []) if lidarr_id else []
            active_cmd = cmd_artist_ids.get(int(lidarr_id)) if lidarr_id else None

            added_recently = False
            try:
                added_dt = datetime.strptime(meta.get("addedAt", ""), "%Y-%m-%dT%H:%M:%SZ").replace(
                    tzinfo=timezone.utc
                )
                added_recently = (now_dt - added_dt).total_seconds() < 180
            except Exception:
                pass

            phase, detail, live_progress = _derive_artist_phase(
                in_lidarr=la is not None,
                monitored=bool((la or {}).get("monitored")),
                track_files=track_files,
                track_count=track_count,
                pct_tracks=pct_tracks,
                a_queue=a_queue,
                a_hist=a_hist,
                active_cmd=active_cmd,
                added_recently=added_recently,
            )

            if phase == "complete":
                completed_artists += 1
            total_track_files += track_files
            total_tracks += track_count

            artists_out.append(
                {
                    "mbid": mbid,
                    "lidarrId": lidarr_id,
                    "name": (la or {}).get("artistName") or meta.get("name"),
                    "origin": meta.get("origin") or "Norway",
                    "disambiguation": meta.get("disambiguation") or "",
                    "addedAt": meta.get("addedAt") or "",
                    "inLidarr": la is not None,
                    "monitored": bool((la or {}).get("monitored")),
                    "rootFolderPath": (la or {}).get("rootFolderPath") or meta.get("rootFolderPath") or "",
                    "path": (la or {}).get("path") or "",
                    "albumCount": album_count,
                    "trackFileCount": track_files,
                    "trackCount": track_count,
                    "percentOfTracks": round(pct_tracks, 1),
                    "sizeOnDisk": size_on_disk,
                    "phase": phase,
                    "detail": detail,
                    "liveProgress": round(live_progress, 1),
                    "activeQueueCount": len(a_queue),
                    "activeCommand": active_cmd or "",
                    "queueItems": a_queue[:3],
                }
            )

        phase_rank = {
            "downloading": 0,
            "importing": 1,
            "warning": 2,
            "failed": 3,
            "searching": 4,
            "queued": 5,
            "partial": 6,
            "missing": 7,
            "pending": 8,
            "complete": 9,
            "removed": 10,
        }
        artists_out.sort(key=lambda a: (phase_rank.get(a["phase"], 99), a.get("addedAt") or ""), reverse=False)

        overall_pct = (100.0 * total_track_files / total_tracks) if total_tracks > 0 else 0.0
        return {
            "configured": True,
            "connected": True,
            "error": None,
            "rootFolderPath": self.store.config.get("rootFolderPath") or "",
            "summary": {
                "trackedCount": len(artists_out),
                "activeDownloads": len(queue_out),
                "completedArtists": completed_artists,
                "totalTrackFiles": total_track_files,
                "totalTracks": total_tracks,
                "overallPercent": round(overall_pct, 1),
            },
            "artists": artists_out,
            "queue": queue_out,
            "history": history_out[:25],
            "commands": active_commands,
            "echoNudges": list(self._echo_nudges),
        }

    def artist_albums(self, lidarr_id: int) -> List[Dict[str, Any]]:
        albums = self.store.lidarr_client().artist_albums(lidarr_id)
        out: List[Dict[str, Any]] = []
        for alb in albums:
            stats = alb.get("statistics") or {}
            tf = int(stats.get("trackFileCount") or 0)
            tc = int(stats.get("trackCount") or stats.get("totalTrackCount") or 0)
            pct = float(stats.get("percentOfTracks") or (100.0 * tf / tc if tc > 0 else 0.0))
            out.append(
                {
                    "id": alb.get("id"),
                    "title": alb.get("title") or "Untitled Album",
                    "albumType": alb.get("albumType") or "Album",
                    "releaseDate": (alb.get("releaseDate") or "")[:10],
                    "monitored": bool(alb.get("monitored")),
                    "trackFileCount": tf,
                    "trackCount": tc,
                    "percentOfTracks": round(pct, 1),
                    "sizeOnDisk": int(stats.get("sizeOnDisk") or 0),
                }
            )
        out.sort(key=lambda a: a.get("releaseDate") or "", reverse=True)
        return out

    # --- AI Model-Assisted Norwegian Artist Discovery & Auto-Search ---

    def test_ai_model(self, overrides: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        ov = overrides or {}
        cfg = self.store.config
        provider = str(ov.get("aiProvider") or cfg.get("aiProvider") or "gemini").strip().lower()
        model = str(ov.get("aiModel") or cfg.get("aiModel") or AI_DEFAULT_MODELS.get(provider, "gemini-2.5-flash")).strip()
        api_key = str(ov.get("aiApiKey") or cfg.get("aiApiKey") or "").strip()
        base_url = str(ov.get("aiBaseUrl") if "aiBaseUrl" in ov else (cfg.get("aiBaseUrl") or "")).strip()
        return self.ai.test_connection(provider=provider, model=model, api_key=api_key, base_url=base_url)

    def start_ai_discovery_job(
        self,
        *,
        criteria: str,
        count: int = 15,
        audience_focus: str = "any",
        exclude_existing: bool = True,
        auto_add: bool = False,
        monitor_mode: Optional[str] = None,
        search_missing: bool = True,
    ) -> Dict[str, Any]:
        cfg = self.store.config
        provider = str(cfg.get("aiProvider") or "gemini").strip().lower()
        model = str(cfg.get("aiModel") or AI_DEFAULT_MODELS.get(provider, "gemini-2.5-flash")).strip()
        api_key = str(cfg.get("aiApiKey") or "").strip()
        base_url = str(cfg.get("aiBaseUrl") or "").strip()

        if provider != "ollama" and not api_key:
            raise AIDiscoveryError(
                f"Configure an AI API Key for {provider.upper()} in ⚙ Settings (or switch to local Ollama) before running AI Discovery."
            )
        if auto_add and not self.store.get_public_config()["configured"]:
            raise LidarrAPIError(400, "Configure Lidarr URL and API Key in ⚙ Settings first to auto-add & start searches.")

        job_id = uuid.uuid4().hex[:12]
        job: Dict[str, Any] = {
            "id": job_id,
            "status": "running",
            "phase": "asking_model",
            "message": f"Asking {provider.capitalize()} ({model}) to find Norwegian artists matching your criteria…",
            "criteria": criteria.strip(),
            "provider": provider,
            "model": model,
            "audienceFocus": audience_focus,
            "excludeExisting": bool(exclude_existing),
            "autoAdd": bool(auto_add),
            "totalSuggested": 0,
            "resolvedCount": 0,
            "addedCount": 0,
            "alreadyInLidarrCount": 0,
            "failedCount": 0,
            "artists": [],
            "unmatched": [],
            "error": None,
            "cancelRequested": False,
            "startedAt": utc_now_iso(),
            "finishedAt": None,
        }
        with self._ai_jobs_lock:
            self._ai_jobs[job_id] = job
            if len(self._ai_jobs) > 25:
                oldest = next(iter(self._ai_jobs))
                if oldest != job_id:
                    self._ai_jobs.pop(oldest, None)

        t = threading.Thread(
            target=self._run_ai_discovery_job,
            kwargs={
                "job_id": job_id,
                "provider": provider,
                "model": model,
                "api_key": api_key,
                "base_url": base_url,
                "criteria": criteria,
                "count": max(3, min(40, int(count))),
                "audience_focus": audience_focus,
                "exclude_existing": bool(exclude_existing),
                "auto_add": bool(auto_add),
                "monitor_mode": monitor_mode,
                "search_missing": bool(search_missing),
            },
            daemon=True,
        )
        t.start()
        return self.get_ai_job(job_id) or job

    def get_ai_job(self, job_id: str) -> Optional[Dict[str, Any]]:
        with self._ai_jobs_lock:
            job = self._ai_jobs.get(job_id)
            if not job:
                return None
            return {
                **job,
                "artists": [dict(a) for a in job["artists"]],
                "unmatched": [dict(u) for u in job["unmatched"]],
            }

    def cancel_ai_job(self, job_id: str) -> Optional[Dict[str, Any]]:
        with self._ai_jobs_lock:
            job = self._ai_jobs.get(job_id)
            if not job:
                return None
            job["cancelRequested"] = True
            if job["status"] == "running":
                job["message"] = "Cancelling AI discovery job…"
        return self.get_ai_job(job_id)

    def _update_ai_job(self, job_id: str, **fields: Any) -> None:
        with self._ai_jobs_lock:
            job = self._ai_jobs.get(job_id)
            if job is not None:
                job.update(fields)

    def _is_ai_job_cancelled(self, job_id: str) -> bool:
        with self._ai_jobs_lock:
            job = self._ai_jobs.get(job_id)
            return bool(job and job.get("cancelRequested"))

    def _resolve_ai_artist(
        self,
        suggestion: Dict[str, str],
        by_mbid: Dict[str, Dict[str, Any]],
        by_name: Dict[str, Dict[str, Any]],
        tracked: Dict[str, Dict[str, Any]],
    ) -> Optional[Dict[str, Any]]:
        name = suggestion["name"]
        norm_target = normalize_match_key(name)

        # 1. Instant match if already in Lidarr
        lidarr_hit = by_name.get(norm_target)
        if lidarr_hit and lidarr_hit.get("foreignArtistId"):
            mbid = str(lidarr_hit["foreignArtistId"]).strip().lower()
            stats = lidarr_hit.get("statistics") or {}
            tf = int(stats.get("trackFileCount") or 0)
            tc = int(stats.get("trackCount") or stats.get("totalTrackCount") or 0)
            pct = float(stats.get("percentOfTracks") or (100.0 * tf / tc if tc > 0 else 0.0))
            return {
                "mbid": mbid,
                "name": lidarr_hit.get("artistName") or name,
                "type": "",
                "country": "NO",
                "origin": suggestion.get("origin") or "Norway",
                "disambiguation": "",
                "years": suggestion.get("era") or "",
                "tags": [t for t in [suggestion.get("genre")] if t],
                "inLidarr": True,
                "lidarrId": lidarr_hit.get("id"),
                "monitored": bool(lidarr_hit.get("monitored")),
                "albumCount": int(stats.get("albumCount") or 0),
                "trackFileCount": tf,
                "trackCount": tc,
                "percentOfTracks": round(pct, 1),
                "rootFolderPath": lidarr_hit.get("rootFolderPath") or "",
                "isTracked": mbid in tracked,
                "aiReason": suggestion.get("reason") or "",
                "aiGenre": suggestion.get("genre") or "",
                "aiEra": suggestion.get("era") or "",
                "aiAudience": suggestion.get("audience") or "",
                "addStatus": "already_in_lidarr",
                "addMessage": "Already in Lidarr",
            }

        # 2. Resolve via MusicBrainz (strict Norway first, then relaxed fallback)
        best: Optional[Dict[str, Any]] = None
        for strict in (True, False):
            try:
                mb_res = self.mb.search_norwegian_artists(query=name, limit=6, offset=0, strict_norway=strict)
                cands = mb_res.get("artists") or []
            except Exception:
                cands = []
            if not cands:
                continue
            exact = next((c for c in cands if normalize_match_key(c["name"]) == norm_target), None)
            if exact:
                best = exact
                break
            # Prefer a Norway candidate if strict=False
            if not strict:
                no_cand = next(
                    (c for c in cands if (c.get("country") or "").upper() == "NO" or "norway" in (c.get("origin") or "").lower()),
                    None,
                )
                best = no_cand or cands[0]
            else:
                best = cands[0]
            if best:
                break

        # 3. Last-resort fallback: ask Lidarr's own metadata lookup
        if not best and self.store.get_public_config()["configured"]:
            try:
                lu = self.store.lidarr_client().lookup_artist(name)
                chosen = next((a for a in lu if normalize_match_key(a.get("artistName") or "") == norm_target), None) or (lu[0] if lu else None)
                if chosen and chosen.get("foreignArtistId"):
                    best = {
                        "mbid": str(chosen["foreignArtistId"]).strip().lower(),
                        "name": chosen.get("artistName") or name,
                        "type": "",
                        "country": "NO",
                        "origin": suggestion.get("origin") or "Norway",
                        "disambiguation": chosen.get("disambiguation") or "",
                        "years": suggestion.get("era") or "",
                        "tags": [t for t in [suggestion.get("genre")] if t],
                    }
            except Exception:
                pass

        if not best:
            return None

        mbid_low = str(best["mbid"]).strip().lower()
        match = by_mbid.get(mbid_low) or by_name.get(normalize_match_key(best["name"]))
        stats = (match or {}).get("statistics") or {}
        tf = int(stats.get("trackFileCount") or 0)
        tc = int(stats.get("trackCount") or stats.get("totalTrackCount") or 0)
        pct = float(stats.get("percentOfTracks") or (100.0 * tf / tc if tc > 0 else 0.0))
        merged_tags = list(best.get("tags") or [])
        if suggestion.get("genre") and suggestion["genre"].lower() not in [t.lower() for t in merged_tags]:
            merged_tags.insert(0, suggestion["genre"])

        return {
            **best,
            "mbid": mbid_low,
            "origin": best.get("origin") or suggestion.get("origin") or "Norway",
            "years": best.get("years") or suggestion.get("era") or "",
            "tags": merged_tags[:6],
            "inLidarr": match is not None,
            "lidarrId": match.get("id") if match else None,
            "monitored": bool(match.get("monitored")) if match else False,
            "albumCount": int(stats.get("albumCount") or 0),
            "trackFileCount": tf,
            "trackCount": tc,
            "percentOfTracks": round(pct, 1),
            "rootFolderPath": (match or {}).get("rootFolderPath") or "",
            "isTracked": mbid_low in tracked,
            "aiReason": suggestion.get("reason") or "",
            "aiGenre": suggestion.get("genre") or "",
            "aiEra": suggestion.get("era") or "",
            "aiAudience": suggestion.get("audience") or "",
            "addStatus": "already_in_lidarr" if match else "",
            "addMessage": "Already in Lidarr" if match else "",
        }

    def _run_ai_discovery_job(
        self,
        *,
        job_id: str,
        provider: str,
        model: str,
        api_key: str,
        base_url: str,
        criteria: str,
        count: int,
        audience_focus: str,
        exclude_existing: bool,
        auto_add: bool,
        monitor_mode: Optional[str],
        search_missing: bool,
    ) -> None:
        try:
            lidarr_artists, _ = self._get_lidarr_artists_cached(max_age=3.0)
            by_mbid: Dict[str, Dict[str, Any]] = {}
            by_name: Dict[str, Dict[str, Any]] = {}
            existing_names: List[str] = []
            for la in lidarr_artists:
                fid = str(la.get("foreignArtistId") or "").strip().lower()
                if fid:
                    by_mbid[fid] = la
                aname = str(la.get("artistName") or "").strip()
                if aname:
                    existing_names.append(aname)
                    nk = normalize_match_key(aname)
                    if nk and nk not in by_name:
                        by_name[nk] = la

            suggestions = self.ai.suggest_norwegian_artists(
                provider=provider,
                model=model,
                api_key=api_key,
                base_url=base_url,
                criteria=criteria,
                count=count,
                audience_focus=audience_focus,
                existing_names=existing_names,
                exclude_existing=exclude_existing,
            )

            if self._is_ai_job_cancelled(job_id):
                self._update_ai_job(job_id, status="cancelled", phase="done", message="Cancelled.", finishedAt=utc_now_iso())
                return

            if not suggestions:
                self._update_ai_job(
                    job_id,
                    status="done",
                    phase="done",
                    message="AI model returned no new Norwegian artist suggestions for those criteria.",
                    finishedAt=utc_now_iso(),
                )
                return

            self._update_ai_job(
                job_id,
                phase="verifying",
                totalSuggested=len(suggestions),
                message=f"Model suggested {len(suggestions)} artists. Verifying on MusicBrainz & checking Lidarr…",
            )

            tracked = self.store.list_tracked()
            seen_mbids: set[str] = set()
            added_cnt = 0
            existing_cnt = 0
            failed_cnt = 0

            for idx, sug in enumerate(suggestions, start=1):
                if self._is_ai_job_cancelled(job_id):
                    self._update_ai_job(
                        job_id,
                        status="cancelled",
                        phase="done",
                        message=f"Cancelled after checking {idx - 1}/{len(suggestions)} artists.",
                        finishedAt=utc_now_iso(),
                    )
                    return

                self._update_ai_job(
                    job_id,
                    message=f"Verifying {idx}/{len(suggestions)}: {sug['name']}…",
                )
                resolved = self._resolve_ai_artist(sug, by_mbid, by_name, tracked)
                if not resolved:
                    with self._ai_jobs_lock:
                        self._ai_jobs[job_id]["unmatched"].append({"name": sug["name"], "reason": "Not found on MusicBrainz"})
                        self._ai_jobs[job_id]["resolvedCount"] = idx
                    continue

                if resolved["mbid"] in seen_mbids:
                    with self._ai_jobs_lock:
                        self._ai_jobs[job_id]["resolvedCount"] = idx
                    continue
                seen_mbids.add(resolved["mbid"])

                if resolved["inLidarr"]:
                    existing_cnt += 1
                    if exclude_existing:
                        with self._ai_jobs_lock:
                            self._ai_jobs[job_id]["alreadyInLidarrCount"] = existing_cnt
                            self._ai_jobs[job_id]["resolvedCount"] = idx
                        continue

                if auto_add and not resolved["inLidarr"]:
                    self._update_ai_job(
                        job_id,
                        phase="adding",
                        message=f"Adding & starting Lidarr search ({idx}/{len(suggestions)}): {resolved['name']}…",
                    )
                    try:
                        add_res = self.add_artist_to_lidarr(
                            mbid=resolved["mbid"],
                            name=resolved["name"],
                            origin=resolved["origin"],
                            disambiguation=resolved.get("disambiguation") or "",
                            tags=resolved.get("tags") or [],
                            monitor_mode=monitor_mode,
                            search_missing=search_missing,
                        )
                        resolved["inLidarr"] = True
                        resolved["isTracked"] = True
                        resolved["lidarrId"] = add_res.get("lidarrId")
                        resolved["addStatus"] = add_res.get("status") or "added"
                        resolved["addMessage"] = add_res.get("message") or "Added & searching"
                        if add_res.get("status") == "added":
                            added_cnt += 1
                        else:
                            existing_cnt += 1
                    except Exception as exc:
                        failed_cnt += 1
                        resolved["addStatus"] = "error"
                        resolved["addMessage"] = str(exc)

                with self._ai_jobs_lock:
                    self._ai_jobs[job_id]["artists"].append(resolved)
                    self._ai_jobs[job_id]["resolvedCount"] = idx
                    self._ai_jobs[job_id]["addedCount"] = added_cnt
                    self._ai_jobs[job_id]["alreadyInLidarrCount"] = existing_cnt
                    self._ai_jobs[job_id]["failedCount"] = failed_cnt

            with self._ai_jobs_lock:
                found_n = len(self._ai_jobs[job_id]["artists"])
            if auto_add:
                done_msg = (
                    f"AI Discovery complete: {added_cnt} new artist(s) added to Lidarr & searching"
                    + (f", {existing_cnt} already in library" if existing_cnt else "")
                    + (f", {failed_cnt} failed" if failed_cnt else "")
                    + "."
                )
            else:
                done_msg = (
                    f"AI Discovery found {found_n} verified Norwegian artist(s)"
                    + (f" ({existing_cnt} already in Lidarr skipped)" if exclude_existing and existing_cnt else "")
                    + ". Review and click Add Selected or Add All New!"
                )
            self._update_ai_job(job_id, status="done", phase="done", message=done_msg, finishedAt=utc_now_iso())
        except Exception as exc:
            self._update_ai_job(
                job_id,
                status="error",
                phase="done",
                error=str(exc),
                message=f"AI Discovery error: {exc}",
                finishedAt=utc_now_iso(),
            )

    def start_source_import_job(
        self,
        *,
        source_kind: str,
        label: str,
        fetcher: Any,
        exclude_existing: bool = True,
        auto_add: bool = False,
        monitor_mode: Optional[str] = None,
        search_missing: bool = True,
        max_items: int = 50,
    ) -> Dict[str, Any]:
        if auto_add and not self.store.get_public_config()["configured"]:
            raise LidarrAPIError(400, "Configure Lidarr URL and API Key in ⚙ Settings first to auto-add & start searches.")

        job_id = uuid.uuid4().hex[:12]
        job: Dict[str, Any] = {
            "id": job_id,
            "status": "running",
            "phase": "fetching_source",
            "message": f"Fetching Norwegian artists from {label}…",
            "criteria": label,
            "provider": source_kind,
            "model": label,
            "excludeExisting": bool(exclude_existing),
            "autoAdd": bool(auto_add),
            "totalSuggested": 0,
            "resolvedCount": 0,
            "addedCount": 0,
            "alreadyInLidarrCount": 0,
            "failedCount": 0,
            "artists": [],
            "unmatched": [],
            "error": None,
            "cancelRequested": False,
            "startedAt": utc_now_iso(),
            "finishedAt": None,
        }
        with self._ai_jobs_lock:
            self._ai_jobs[job_id] = job
            if len(self._ai_jobs) > 25:
                oldest = next(iter(self._ai_jobs))
                if oldest != job_id:
                    self._ai_jobs.pop(oldest, None)

        def worker() -> None:
            try:
                lidarr_artists, _ = self._get_lidarr_artists_cached(max_age=3.0)
                by_mbid: Dict[str, Dict[str, Any]] = {}
                by_name: Dict[str, Dict[str, Any]] = {}
                for la in lidarr_artists:
                    fid = str(la.get("foreignArtistId") or "").strip().lower()
                    if fid:
                        by_mbid[fid] = la
                    nk = normalize_match_key(la.get("artistName") or "")
                    if nk and nk not in by_name:
                        by_name[nk] = la

                raw_candidates = fetcher()
                if self._is_ai_job_cancelled(job_id):
                    self._update_ai_job(job_id, status="cancelled", phase="done", message="Cancelled.", finishedAt=utc_now_iso())
                    return

                # Fast-skip artists already in Lidarr BEFORE hitting MusicBrainz so we can grab max_items NEW ones!
                existing_skipped = 0
                candidates: List[Dict[str, str]] = []
                for c in raw_candidates:
                    if exclude_existing and normalize_match_key(c["name"]) in by_name:
                        existing_skipped += 1
                        continue
                    candidates.append(c)
                    if len(candidates) >= max(1, min(200, int(max_items))):
                        break

                if not candidates:
                    self._update_ai_job(
                        job_id,
                        status="done",
                        phase="done",
                        alreadyInLidarrCount=existing_skipped,
                        message=(
                            f"All {existing_skipped} matching artists from {label} are already in your Lidarr library!"
                            if existing_skipped
                            else f"No artists found from {label}."
                        ),
                        finishedAt=utc_now_iso(),
                    )
                    return

                self._update_ai_job(
                    job_id,
                    phase="verifying",
                    totalSuggested=len(candidates),
                    alreadyInLidarrCount=existing_skipped,
                    message=f"Found {len(candidates)} artist(s) from {label}"
                    + (f" ({existing_skipped} already in Lidarr skipped)" if existing_skipped else "")
                    + ". Verifying on MusicBrainz…",
                )

                tracked = self.store.list_tracked()
                seen_mbids: set[str] = set()
                added_cnt = 0
                failed_cnt = 0

                for idx, cand in enumerate(candidates, start=1):
                    if self._is_ai_job_cancelled(job_id):
                        self._update_ai_job(
                            job_id,
                            status="cancelled",
                            phase="done",
                            message=f"Cancelled after {idx - 1}/{len(candidates)} artists.",
                            finishedAt=utc_now_iso(),
                        )
                        return

                    self._update_ai_job(job_id, message=f"Verifying {idx}/{len(candidates)}: {cand['name']}…")
                    resolved = self._resolve_ai_artist(cand, by_mbid, by_name, tracked)
                    if not resolved:
                        with self._ai_jobs_lock:
                            self._ai_jobs[job_id]["unmatched"].append({"name": cand["name"], "reason": "Not found on MusicBrainz"})
                            self._ai_jobs[job_id]["resolvedCount"] = idx
                        continue

                    if resolved["mbid"] in seen_mbids:
                        with self._ai_jobs_lock:
                            self._ai_jobs[job_id]["resolvedCount"] = idx
                        continue
                    seen_mbids.add(resolved["mbid"])

                    if resolved["inLidarr"]:
                        existing_skipped += 1
                        if exclude_existing:
                            with self._ai_jobs_lock:
                                self._ai_jobs[job_id]["alreadyInLidarrCount"] = existing_skipped
                                self._ai_jobs[job_id]["resolvedCount"] = idx
                            continue

                    if auto_add and not resolved["inLidarr"]:
                        self._update_ai_job(
                            job_id,
                            phase="adding",
                            message=f"Adding & starting Lidarr search ({idx}/{len(candidates)}): {resolved['name']}…",
                        )
                        try:
                            add_res = self.add_artist_to_lidarr(
                                mbid=resolved["mbid"],
                                name=resolved["name"],
                                origin=resolved["origin"],
                                disambiguation=resolved.get("disambiguation") or "",
                                tags=resolved.get("tags") or [],
                                monitor_mode=monitor_mode,
                                search_missing=search_missing,
                            )
                            resolved["inLidarr"] = True
                            resolved["isTracked"] = True
                            resolved["lidarrId"] = add_res.get("lidarrId")
                            resolved["addStatus"] = add_res.get("status") or "added"
                            resolved["addMessage"] = add_res.get("message") or "Added & searching"
                            if add_res.get("status") == "added":
                                added_cnt += 1
                            else:
                                existing_skipped += 1
                        except Exception as exc:
                            failed_cnt += 1
                            resolved["addStatus"] = "error"
                            resolved["addMessage"] = str(exc)

                    with self._ai_jobs_lock:
                        self._ai_jobs[job_id]["artists"].append(resolved)
                        self._ai_jobs[job_id]["resolvedCount"] = idx
                        self._ai_jobs[job_id]["addedCount"] = added_cnt
                        self._ai_jobs[job_id]["alreadyInLidarrCount"] = existing_skipped
                        self._ai_jobs[job_id]["failedCount"] = failed_cnt

                with self._ai_jobs_lock:
                    found_n = len(self._ai_jobs[job_id]["artists"])
                done_msg = (
                    f"{label}: {added_cnt} new artist(s) added to Lidarr & searching"
                    + (f", {existing_skipped} already in library" if existing_skipped else "")
                    + (f", {failed_cnt} failed" if failed_cnt else "")
                    + "."
                    if auto_add
                    else f"{label}: {found_n} verified Norwegian artist(s) ready"
                    + (f" ({existing_skipped} already in Lidarr skipped)" if exclude_existing and existing_skipped else "")
                    + "."
                )
                self._update_ai_job(job_id, status="done", phase="done", message=done_msg, finishedAt=utc_now_iso())
            except Exception as exc:
                self._update_ai_job(
                    job_id,
                    status="error",
                    phase="done",
                    error=str(exc),
                    message=f"{label} import error: {exc}",
                    finishedAt=utc_now_iso(),
                )

        threading.Thread(target=worker, daemon=True).start()
        return self.get_ai_job(job_id) or job

    def start_wikipedia_import_job(
        self,
        *,
        categories: List[str],
        include_subcats: bool = False,
        name_filter: str = "",
        limit: int = 30,
        exclude_existing: bool = True,
        auto_add: bool = False,
        monitor_mode: Optional[str] = None,
        search_missing: bool = True,
    ) -> Dict[str, Any]:
        cats = [normalize_wikipedia_category(c) for c in categories if normalize_wikipedia_category(c)]
        if not cats:
            raise AIDiscoveryError("Select at least one Norwegian Wikipedia category or paste a Kategori: URL.")
        cap = max(1, min(200, int(limit)))
        label = "Wikipedia (" + ", ".join(c.replace("Kategori:", "") for c in cats[:2]) + (f" +{len(cats)-2}" if len(cats) > 2 else "") + ")"

        def fetcher() -> List[Dict[str, str]]:
            # Fetch extra candidates so skipping already-owned artists still fills `cap`
            fetch_cap = min(500, cap * 3 if exclude_existing else cap)
            return self.wiki.fetch_category_artists(
                cats,
                include_subcats=include_subcats,
                name_filter=name_filter,
                max_artists=fetch_cap,
            )

        return self.start_source_import_job(
            source_kind="wikipedia",
            label=label,
            fetcher=fetcher,
            exclude_existing=exclude_existing,
            auto_add=auto_add,
            monitor_mode=monitor_mode,
            search_missing=search_missing,
            max_items=cap,
        )

    def start_spotify_import_job(
        self,
        *,
        playlist_urls: List[str],
        limit: int = 60,
        exclude_existing: bool = True,
        auto_add: bool = False,
        monitor_mode: Optional[str] = None,
        search_missing: bool = True,
    ) -> Dict[str, Any]:
        clean_urls = [u.strip() for u in playlist_urls if extract_spotify_playlist_id(u)]
        if not clean_urls:
            raise AIDiscoveryError("Paste at least one valid public Spotify playlist URL (e.g. https://open.spotify.com/playlist/...).")
        cap = max(1, min(200, int(limit)))
        label = "Spotify Playlist" if len(clean_urls) == 1 else f"{len(clean_urls)} Spotify Playlists"

        def fetcher() -> List[Dict[str, str]]:
            combined: List[Dict[str, str]] = []
            seen: set[str] = set()
            for u in clean_urls:
                res = self.spotify.fetch_playlist_artists(u, max_artists=200)
                for a in res.get("artists") or []:
                    k = normalize_match_key(a["name"])
                    if k and k not in seen:
                        seen.add(k)
                        combined.append(a)
            return combined

        return self.start_source_import_job(
            source_kind="spotify",
            label=label,
            fetcher=fetcher,
            exclude_existing=exclude_existing,
            auto_add=auto_add,
            monitor_mode=monitor_mode,
            search_missing=search_missing,
            max_items=cap,
        )

    def start_pasted_list_import_job(
        self,
        *,
        raw_text: str,
        limit: int = 100,
        exclude_existing: bool = True,
        auto_add: bool = False,
        monitor_mode: Optional[str] = None,
        search_missing: bool = True,
    ) -> Dict[str, Any]:
        names: List[str] = []
        seen: set[str] = set()
        for line in re.split(r"[\r\n,;]+", raw_text or ""):
            cleaned = re.sub(r"^\s*(?:\d+[\.\)]\s*|[-•*]\s*)", "", line).strip()
            k = normalize_match_key(cleaned)
            if k and k not in seen:
                seen.add(k)
                names.append(cleaned)
        if not names:
            raise AIDiscoveryError("Paste at least one artist name (one per line or comma-separated).")

        def fetcher() -> List[Dict[str, str]]:
            return [
                {
                    "name": n,
                    "origin": "Norway",
                    "genre": "",
                    "era": "",
                    "audience": "",
                    "reason": "From pasted artist list",
                }
                for n in names
            ]

        return self.start_source_import_job(
            source_kind="paste",
            label=f"Pasted List ({len(names)})",
            fetcher=fetcher,
            exclude_existing=exclude_existing,
            auto_add=auto_add,
            monitor_mode=monitor_mode,
            search_missing=search_missing,
            max_items=max(1, min(200, int(limit))),
        )

    def start_webpage_import_job(
        self,
        *,
        page_url: str,
        limit: int = 100,
        exclude_existing: bool = True,
        auto_add: bool = False,
        monitor_mode: Optional[str] = None,
        search_missing: bool = True,
    ) -> Dict[str, Any]:
        clean = normalize_url(page_url)
        if not clean:
            raise AIDiscoveryError("Paste a valid public web page URL (e.g. NRK article URL).")
        cap = max(1, min(200, int(limit)))
        host = urllib.parse.urlparse(clean).netloc or "Web Page"

        def fetcher() -> List[Dict[str, str]]:
            res = self.webpage.fetch_artists(
                clean,
                ai_client=self.ai,
                ai_cfg=dict(self.store.config),
                max_artists=min(250, cap * 2 if exclude_existing else cap),
            )
            return list(res.get("artists") or [])

        return self.start_source_import_job(
            source_kind="webpage",
            label=f"Web Page ({host})",
            fetcher=fetcher,
            exclude_existing=exclude_existing,
            auto_add=auto_add,
            monitor_mode=monitor_mode,
            search_missing=search_missing,
            max_items=cap,
        )


def _queue_phase(q: Dict[str, Any], messages: List[str]) -> str:
    st = str(q.get("status") or "").lower()
    td_status = str(q.get("trackedDownloadStatus") or "").lower()
    td_state = str(q.get("trackedDownloadState") or "").lower()
    if st == "failed" or td_status == "error" or td_state in ("failed", "failedpending"):
        return "failed"
    if td_status == "warning" or st == "warning" or (messages and td_state in ("importpending", "importblocked")):
        return "warning"
    if td_state in ("importing", "importpending") or st == "completed":
        return "importing"
    if st == "paused":
        return "paused"
    if st == "downloading" or td_state == "downloading":
        return "downloading"
    return "queued"


def _derive_artist_phase(
    *,
    in_lidarr: bool,
    monitored: bool,
    track_files: int,
    track_count: int,
    pct_tracks: float,
    a_queue: List[Dict[str, Any]],
    a_hist: List[Dict[str, Any]],
    active_cmd: Optional[str],
    added_recently: bool,
) -> Tuple[str, str, float]:
    if not in_lidarr:
        return "removed", "Not found in Lidarr (may have been removed)", 0.0

    if a_queue:
        primary = a_queue[0]
        ph = primary["phase"]
        alb = primary.get("albumTitle") or primary.get("title") or "Release"
        qual = f" • {primary['quality']}" if primary.get("quality") else ""
        eta = f" • ETA {primary['timeleft']}" if primary.get("timeleft") else ""
        if ph in ("warning", "failed"):
            diag = primary.get("diagnostic") or "Check Lidarr queue"
            return ph, f"{alb}: {diag}", primary.get("progress", 0.0)
        if ph == "importing":
            return "importing", f"Importing {alb}{qual}", 95.0
        if ph == "downloading":
            return "downloading", f"Downloading {alb}{qual} ({primary['progress']:.0f}%{eta})", primary.get("progress", 0.0)
        return "queued", f"Queued: {alb}{qual}", primary.get("progress", 0.0)

    if active_cmd:
        return "searching", f"Lidarr running {active_cmd}…", pct_tracks

    if track_count > 0 and (pct_tracks >= 99.5 or track_files >= track_count):
        return "complete", f"All {track_files} tracks imported into library", 100.0

    if track_files > 0:
        return "partial", f"{track_files} of {track_count} tracks imported ({pct_tracks:.0f}%)", pct_tracks

    if added_recently:
        return "searching", "Metadata refreshing / searching indexers…", 0.0

    # Check if latest history event failed
    if a_hist:
        ev_type = str(a_hist[0].get("eventType") or "").lower()
        if "failed" in ev_type:
            return "failed", f"Last download failed: {a_hist[0].get('albumTitle') or ''}".strip(), 0.0
        if "grabbed" in ev_type:
            return "queued", f"Grabbed: {a_hist[0].get('albumTitle') or ''}".strip(), 0.0

    if track_count > 0:
        return "missing", f"0 of {track_count} tracks downloaded yet" + ("" if monitored else " (unmonitored)"), 0.0

    return "pending", "Added to Lidarr — waiting for album metadata", 0.0


def build_handler(service: NorwegianLidarrService):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:
            # Keep terminal output quiet and clean
            if os.environ.get("NORWEGIAN_LIDARR_DEBUG"):
                super().log_message(format, *args)

        def _send_json(self, status: int, data: Any) -> None:
            body = json.dumps(data).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def _send_html(self, html_text: str) -> None:
            body = html_text.encode("utf-8")
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def _read_json(self) -> Dict[str, Any]:
            length = int(self.headers.get("Content-Length") or 0)
            if length <= 0:
                return {}
            if length > 2_000_000:
                raise ValueError("Request body too large")
            raw = self.rfile.read(length)
            parsed = json.loads(raw.decode("utf-8"))
            if not isinstance(parsed, dict):
                raise ValueError("Expected JSON object")
            return parsed

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            path = parsed.path
            qs = urllib.parse.parse_qs(parsed.query)

            try:
                if path in ("/", "/index.html"):
                    self._send_html(HTML_PAGE)
                    return

                if path == "/api/config":
                    self._send_json(HTTPStatus.OK, service.store.get_public_config())
                    return

                if path == "/api/lidarr/test":
                    self._send_json(HTTPStatus.OK, service.test_lidarr())
                    return

                if path == "/api/search":
                    q = (qs.get("q") or [""])[0]
                    genre = (qs.get("genre") or [""])[0]
                    artist_type = (qs.get("type") or [""])[0]
                    limit = int((qs.get("limit") or ["25"])[0])
                    offset = int((qs.get("offset") or ["0"])[0])
                    strict_no = (qs.get("strictNorway") or ["1"])[0] not in ("0", "false", "no")
                    res = service.search_artists(
                        query=q,
                        genre=genre,
                        artist_type=artist_type,
                        limit=limit,
                        offset=offset,
                        strict_norway=strict_no,
                    )
                    self._send_json(HTTPStatus.OK, res)
                    return

                if path == "/api/monitor":
                    self._send_json(HTTPStatus.OK, service.monitor_snapshot())
                    return

                m_albums = re.match(r"^/api/artist/(\d+)/albums$", path)
                if m_albums:
                    artist_id = int(m_albums.group(1))
                    self._send_json(HTTPStatus.OK, {"albums": service.artist_albums(artist_id)})
                    return

                m_job = re.match(r"^/api/ai/jobs/([a-zA-Z0-9_-]+)$", path)
                if m_job:
                    job = service.get_ai_job(m_job.group(1))
                    if not job:
                        self._send_json(HTTPStatus.NOT_FOUND, {"error": "AI discovery job not found"})
                        return
                    self._send_json(HTTPStatus.OK, job)
                    return

                self._send_json(HTTPStatus.NOT_FOUND, {"error": "Not found"})
            except AIDiscoveryError as exc:
                self._send_json(HTTPStatus.BAD_GATEWAY if exc.status_code >= 500 else HTTPStatus.BAD_REQUEST, {"error": exc.message})
            except LidarrAPIError as exc:
                self._send_json(HTTPStatus.BAD_GATEWAY if exc.status_code >= 500 else HTTPStatus.BAD_REQUEST, {"error": exc.message})
            except Exception as exc:
                self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": str(exc)})

        def do_POST(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            path = parsed.path

            try:
                body = self._read_json()

                if path == "/api/config":
                    updated = service.store.update_config(body)
                    service.invalidate_lidarr_cache()
                    self._send_json(HTTPStatus.OK, {"ok": True, "config": updated})
                    return

                if path == "/api/add":
                    res = service.add_artist_to_lidarr(
                        mbid=str(body.get("mbid") or ""),
                        name=str(body.get("name") or ""),
                        origin=str(body.get("origin") or "Norway"),
                        disambiguation=str(body.get("disambiguation") or ""),
                        tags=body.get("tags") if isinstance(body.get("tags"), list) else [],
                        monitor_mode=body.get("monitorMode"),
                        search_missing=body.get("searchMissing"),
                    )
                    self._send_json(HTTPStatus.OK, res)
                    return

                if path == "/api/add-batch":
                    items = body.get("artists") or []
                    if not isinstance(items, list) or not items:
                        self._send_json(HTTPStatus.BAD_REQUEST, {"error": "Provide a non-empty 'artists' list"})
                        return
                    monitor_mode = body.get("monitorMode")
                    search_missing = body.get("searchMissing")
                    results: List[Dict[str, Any]] = []
                    added_count = 0
                    existing_count = 0
                    error_count = 0
                    for item in items:
                        if not isinstance(item, dict):
                            continue
                        try:
                            r = service.add_artist_to_lidarr(
                                mbid=str(item.get("mbid") or ""),
                                name=str(item.get("name") or ""),
                                origin=str(item.get("origin") or "Norway"),
                                disambiguation=str(item.get("disambiguation") or ""),
                                tags=item.get("tags") if isinstance(item.get("tags"), list) else [],
                                monitor_mode=monitor_mode,
                                search_missing=search_missing,
                            )
                            if r.get("status") == "added":
                                added_count += 1
                            else:
                                existing_count += 1
                            results.append({"mbid": item.get("mbid"), "name": item.get("name"), **r})
                        except Exception as exc:
                            error_count += 1
                            results.append(
                                {
                                    "mbid": item.get("mbid"),
                                    "name": item.get("name"),
                                    "ok": False,
                                    "status": "error",
                                    "error": str(exc),
                                }
                            )
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "ok": error_count == 0,
                            "added": added_count,
                            "alreadyExisted": existing_count,
                            "errors": error_count,
                            "results": results,
                        },
                    )
                    return

                if path == "/api/tracked/sync-tagged":
                    self._send_json(HTTPStatus.OK, service.sync_tagged_from_lidarr())
                    return

                m_search = re.match(r"^/api/artist/(\d+)/search$", path)
                if m_search:
                    aid = int(m_search.group(1))
                    cmd = service.store.lidarr_client().trigger_artist_search(aid)
                    self._send_json(HTTPStatus.OK, {"ok": True, "command": cmd})
                    return

                m_refresh = re.match(r"^/api/artist/(\d+)/refresh$", path)
                if m_refresh:
                    aid = int(m_refresh.group(1))
                    cmd = service.store.lidarr_client().trigger_artist_refresh(aid)
                    self._send_json(HTTPStatus.OK, {"ok": True, "command": cmd})
                    return

                m_alb_search = re.match(r"^/api/album/(\d+)/search$", path)
                if m_alb_search:
                    album_id = int(m_alb_search.group(1))
                    client = service.store.lidarr_client()
                    client.monitor_album(album_id, True)
                    cmd = client.trigger_album_search(album_id)
                    self._send_json(HTTPStatus.OK, {"ok": True, "command": cmd})
                    return

                if path == "/api/echo/scan":
                    cfg = service.store.config
                    res = nudge_echo_server(
                        cfg.get("echoServerUrl", ""),
                        cfg.get("echoServerPin", ""),
                        full_scan=True,
                    )
                    status = HTTPStatus.OK if res.get("ok") else HTTPStatus.BAD_REQUEST
                    self._send_json(status, res)
                    return

                if path == "/api/ai/test":
                    res = service.test_ai_model(overrides=body)
                    self._send_json(HTTPStatus.OK, res)
                    return

                if path == "/api/ai/discover":
                    criteria = str(body.get("criteria") or "").strip()
                    count = _safe_int(body.get("count")) or 15
                    audience_focus = str(body.get("audienceFocus") or "any").strip().lower()
                    exclude_existing = bool(body.get("excludeExisting", True))
                    auto_add = bool(body.get("autoAdd", False))
                    monitor_mode = body.get("monitorMode")
                    search_missing = bool(body.get("searchMissing", True))
                    job = service.start_ai_discovery_job(
                        criteria=criteria,
                        count=count,
                        audience_focus=audience_focus,
                        exclude_existing=exclude_existing,
                        auto_add=auto_add,
                        monitor_mode=monitor_mode,
                        search_missing=search_missing,
                    )
                    self._send_json(HTTPStatus.ACCEPTED, job)
                    return

                if path == "/api/sources/wikipedia":
                    cats = body.get("categories") or []
                    if isinstance(cats, str):
                        cats = [line.strip() for line in re.split(r"[\n,]+", cats) if line.strip()]
                    job = service.start_wikipedia_import_job(
                        categories=cats,
                        include_subcats=bool(body.get("includeSubcats", False)),
                        name_filter=str(body.get("nameFilter") or ""),
                        limit=_safe_int(body.get("limit")) or 30,
                        exclude_existing=bool(body.get("excludeExisting", True)),
                        auto_add=bool(body.get("autoAdd", False)),
                        monitor_mode=body.get("monitorMode"),
                        search_missing=bool(body.get("searchMissing", True)),
                    )
                    self._send_json(HTTPStatus.ACCEPTED, job)
                    return

                if path == "/api/sources/spotify":
                    urls = body.get("playlistUrls") or []
                    if isinstance(urls, str):
                        urls = [line.strip() for line in re.split(r"[\s,]+", urls) if line.strip()]
                    elif body.get("playlistUrl"):
                        urls = [str(body["playlistUrl"]).strip()]
                    job = service.start_spotify_import_job(
                        playlist_urls=urls,
                        limit=_safe_int(body.get("limit")) or 60,
                        exclude_existing=bool(body.get("excludeExisting", True)),
                        auto_add=bool(body.get("autoAdd", False)),
                        monitor_mode=body.get("monitorMode"),
                        search_missing=bool(body.get("searchMissing", True)),
                    )
                    self._send_json(HTTPStatus.ACCEPTED, job)
                    return

                if path == "/api/sources/paste":
                    job = service.start_pasted_list_import_job(
                        raw_text=str(body.get("text") or ""),
                        limit=_safe_int(body.get("limit")) or 100,
                        exclude_existing=bool(body.get("excludeExisting", True)),
                        auto_add=bool(body.get("autoAdd", False)),
                        monitor_mode=body.get("monitorMode"),
                        search_missing=bool(body.get("searchMissing", True)),
                    )
                    self._send_json(HTTPStatus.ACCEPTED, job)
                    return

                if path == "/api/sources/webpage":
                    job = service.start_webpage_import_job(
                        page_url=str(body.get("url") or ""),
                        limit=_safe_int(body.get("limit")) or 100,
                        exclude_existing=bool(body.get("excludeExisting", True)),
                        auto_add=bool(body.get("autoAdd", False)),
                        monitor_mode=body.get("monitorMode"),
                        search_missing=bool(body.get("searchMissing", True)),
                    )
                    self._send_json(HTTPStatus.ACCEPTED, job)
                    return

                m_cancel = re.match(r"^/api/ai/jobs/([a-zA-Z0-9_-]+)/cancel$", path)
                if m_cancel:
                    job = service.cancel_ai_job(m_cancel.group(1))
                    if not job:
                        self._send_json(HTTPStatus.NOT_FOUND, {"error": "AI discovery job not found"})
                        return
                    self._send_json(HTTPStatus.OK, job)
                    return

                self._send_json(HTTPStatus.NOT_FOUND, {"error": "Not found"})
            except AIDiscoveryError as exc:
                self._send_json(HTTPStatus.BAD_GATEWAY if exc.status_code >= 500 else HTTPStatus.BAD_REQUEST, {"error": exc.message})
            except LidarrAPIError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": exc.message})
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
            except Exception as exc:
                self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": str(exc)})

        def do_DELETE(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            path = parsed.path
            m_del = re.match(r"^/api/tracked/([^/]+)$", path)
            if m_del:
                mbid = urllib.parse.unquote(m_del.group(1))
                removed = service.store.remove_tracked(mbid)
                self._send_json(HTTPStatus.OK, {"ok": True, "removed": removed})
                return
            self._send_json(HTTPStatus.NOT_FOUND, {"error": "Not found"})

    return Handler


HTML_PAGE = r"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>Norwegian Artists → Lidarr</title>
<style>
  :root {
    --bg: #0c0f16;
    --panel: #141925;
    --panel-2: #1b2232;
    --border: rgba(255, 255, 255, 0.09);
    --text: #eef2f9;
    --muted: #93a0b8;
    --accent: #38bdf8;
    --accent-2: #818cf8;
    --norway-red: #ef4444;
    --ok: #34d399;
    --warn: #fbbf24;
    --err: #f87171;
    --radius: 12px;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Roboto, sans-serif;
    background: radial-gradient(circle at top right, rgba(56, 189, 248, 0.09), transparent 40%),
                radial-gradient(circle at top left, rgba(239, 68, 68, 0.07), transparent 35%),
                var(--bg);
    color: var(--text);
    line-height: 1.45;
  }
  .wrap { max-width: 1420px; margin: 0 auto; padding: 18px 20px 44px; }

  /* Header */
  header {
    display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between;
    gap: 12px; padding: 14px 18px; background: var(--panel); border: 1px solid var(--border);
    border-radius: var(--radius); margin-bottom: 16px;
  }
  .brand { display: flex; align-items: center; gap: 12px; }
  .flag {
    width: 34px; height: 24px; border-radius: 5px; position: relative; overflow: hidden;
    background: #ba0c2f; border: 1px solid rgba(255,255,255,0.2); flex-shrink: 0;
  }
  .flag::before {
    content: ""; position: absolute; left: 9px; top: 0; width: 6px; height: 100%;
    background: #fff; box-shadow: inset 1.5px 0 0 #fff, inset -1.5px 0 0 #fff;
  }
  .flag::after {
    content: ""; position: absolute; left: 0; top: 9px; width: 100%; height: 6px;
    background: #fff;
  }
  .flag span {
    position: absolute; inset: 0;
  }
  .flag span::before {
    content: ""; position: absolute; left: 10.5px; top: 0; width: 3px; height: 100%; background: #00205b; z-index: 2;
  }
  .flag span::after {
    content: ""; position: absolute; left: 0; top: 10.5px; width: 100%; height: 3px; background: #00205b; z-index: 2;
  }
  .brand h1 { font-size: 18px; margin: 0; letter-spacing: -0.01em; }
  .brand p { margin: 2px 0 0; font-size: 12px; color: var(--muted); }
  .hdr-actions { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }

  .pill {
    display: inline-flex; align-items: center; gap: 6px; padding: 5px 10px;
    border-radius: 999px; font-size: 12px; background: var(--panel-2); border: 1px solid var(--border);
    color: var(--muted);
  }
  .dot { width: 8px; height: 8px; border-radius: 50%; background: var(--muted); }
  .dot.ok { background: var(--ok); box-shadow: 0 0 8px rgba(52, 211, 153, 0.7); }
  .dot.err { background: var(--err); }
  .dot.warn { background: var(--warn); }

  button, .btn {
    font: inherit; font-size: 13px; font-weight: 550; cursor: pointer;
    border-radius: 9px; border: 1px solid var(--border); background: var(--panel-2);
    color: var(--text); padding: 7px 12px; transition: all 0.14s ease;
  }
  button:hover:not(:disabled) { border-color: rgba(255,255,255,0.24); background: #232c40; }
  button:disabled { opacity: 0.48; cursor: not-allowed; }
  button.primary {
    background: linear-gradient(135deg, #0ea5e9, #6366f1); border-color: transparent; color: #fff;
  }
  button.primary:hover:not(:disabled) { filter: brightness(1.08); }
  button.good { background: rgba(52, 211, 153, 0.16); border-color: rgba(52, 211, 153, 0.4); color: #6ee7b7; }
  button.danger { background: rgba(248, 113, 113, 0.12); border-color: rgba(248, 113, 113, 0.35); color: #fca5a5; }
  button.sm { padding: 4px 9px; font-size: 12px; border-radius: 7px; }

  input, select, textarea {
    font: inherit; font-size: 13px; color: var(--text); background: #0e131e;
    border: 1px solid var(--border); border-radius: 9px; padding: 8px 11px; outline: none;
  }
  input:focus, select:focus, textarea:focus { border-color: var(--accent); }
  textarea { width: 100%; resize: vertical; min-height: 68px; line-height: 1.45; }
  .ai-reason { font-size: 12px; color: #cbd5e1; margin-top: 4px; line-height: 1.4; }
  .ai-controls { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; margin-top: 8px; }
  .ai-actions { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 10px; }
  .ai-progress-box {
    margin: 10px 0; padding: 10px 12px; border-radius: 10px;
    background: rgba(99, 102, 241, 0.12); border: 1px solid rgba(129, 140, 248, 0.35);
    font-size: 12.5px; color: #e0e7ff;
  }
  .settings-section-title {
    font-size: 12px; font-weight: 700; text-transform: uppercase; letter-spacing: 0.06em;
    color: var(--accent); margin: 14px 0 8px; padding-top: 12px; border-top: 1px solid var(--border);
  }

  /* Settings Drawer */
  #settingsPanel {
    display: none; background: var(--panel); border: 1px solid var(--border);
    border-radius: var(--radius); padding: 16px 18px; margin-bottom: 16px;
  }
  #settingsPanel.open { display: block; }
  .settings-grid {
    display: grid; grid-template-columns: repeat(auto-fit, minmax(230px, 1fr)); gap: 12px;
  }
  .field label { display: block; font-size: 11.5px; color: var(--muted); margin-bottom: 4px; }
  .field input, .field select { width: 100%; }
  .field .hint { font-size: 11px; color: var(--muted); margin-top: 3px; }
  .settings-footer {
    margin-top: 14px; display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 10px;
    padding-top: 12px; border-top: 1px solid var(--border);
  }

  /* Main 2-column layout */
  .grid {
    display: grid; grid-template-columns: minmax(420px, 1.05fr) minmax(420px, 1fr); gap: 16px;
    align-items: start;
  }
  @media (max-width: 1020px) {
    .grid { grid-template-columns: 1fr; }
  }
  .card {
    background: var(--panel); border: 1px solid var(--border);
    border-radius: var(--radius); padding: 16px;
  }
  .card-title {
    display: flex; align-items: center; justify-content: space-between; gap: 10px;
    margin: 0 0 12px; font-size: 15px; font-weight: 650;
  }

  /* Search controls */
  .search-row { display: flex; gap: 8px; flex-wrap: wrap; }
  .search-row input { flex: 1 1 200px; }
  .chips { display: flex; flex-wrap: wrap; gap: 6px; margin: 10px 0 12px; }
  .chip {
    padding: 4px 10px; border-radius: 999px; font-size: 12px; cursor: pointer;
    background: var(--panel-2); border: 1px solid var(--border); color: var(--muted);
  }
  .chip:hover { color: var(--text); border-color: rgba(255,255,255,0.22); }
  .chip.active { background: rgba(56, 189, 248, 0.16); color: #7dd3fc; border-color: rgba(56, 189, 248, 0.5); }

  .batch-bar {
    display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 8px;
    padding: 9px 11px; background: var(--panel-2); border: 1px solid var(--border);
    border-radius: 9px; margin-bottom: 10px; font-size: 12px;
  }
  .batch-bar .left, .batch-bar .right { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }

  .list { display: flex; flex-direction: column; gap: 8px; }
  .artist-row {
    display: flex; align-items: flex-start; justify-content: space-between; gap: 10px;
    padding: 11px 12px; border-radius: 10px; background: #101521; border: 1px solid var(--border);
  }
  .artist-row:hover { border-color: rgba(255,255,255,0.16); }
  .artist-left { display: flex; align-items: flex-start; gap: 10px; min-width: 0; flex: 1; }
  .artist-left input[type=checkbox] { margin-top: 4px; width: 15px; height: 15px; accent-color: var(--accent); }
  .artist-info { min-width: 0; flex: 1; }
  .artist-name { font-weight: 600; font-size: 14px; display: flex; align-items: center; flex-wrap: wrap; gap: 6px; }
  .artist-meta { font-size: 12px; color: var(--muted); margin-top: 2px; }
  .tags { display: flex; flex-wrap: wrap; gap: 4px; margin-top: 5px; }
  .tag { font-size: 11px; padding: 1px 7px; border-radius: 999px; background: rgba(255,255,255,0.06); color: #b7c3da; }

  /* Badges */
  .badge {
    display: inline-flex; align-items: center; gap: 4px; font-size: 10.5px; font-weight: 650;
    letter-spacing: 0.03em; text-transform: uppercase; padding: 2px 7px; border-radius: 999px;
  }
  .b-ok { background: rgba(52, 211, 153, 0.16); color: #6ee7b7; border: 1px solid rgba(52, 211, 153, 0.35); }
  .b-dl { background: rgba(56, 189, 248, 0.18); color: #7dd3fc; border: 1px solid rgba(56, 189, 248, 0.4); }
  .b-imp { background: rgba(129, 140, 248, 0.2); color: #c7d2fe; border: 1px solid rgba(129, 140, 248, 0.4); }
  .b-warn { background: rgba(251, 191, 36, 0.16); color: #fde68a; border: 1px solid rgba(251, 191, 36, 0.35); }
  .b-err { background: rgba(248, 113, 113, 0.16); color: #fca5a5; border: 1px solid rgba(248, 113, 113, 0.35); }
  .b-muted { background: rgba(255,255,255,0.07); color: var(--muted); border: 1px solid var(--border); }

  /* Monitor Stats */
  .stats-grid {
    display: grid; grid-template-columns: repeat(4, 1fr); gap: 8px; margin-bottom: 12px;
  }
  @media (max-width: 600px) { .stats-grid { grid-template-columns: repeat(2, 1fr); } }
  .stat {
    background: #101521; border: 1px solid var(--border); border-radius: 10px; padding: 10px 12px;
  }
  .stat .k { font-size: 11px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.04em; }
  .stat .v { font-size: 20px; font-weight: 700; margin-top: 2px; }

  .progress-wrap {
    height: 7px; background: rgba(255,255,255,0.08); border-radius: 999px; overflow: hidden; margin-top: 7px;
  }
  .progress-bar {
    height: 100%; border-radius: 999px; background: linear-gradient(90deg, #38bdf8, #818cf8);
    transition: width 0.35s ease;
  }
  .progress-bar.done { background: linear-gradient(90deg, #10b981, #34d399); }
  .progress-bar.warn { background: var(--warn); }
  .progress-bar.err { background: var(--err); }

  .sub-tabs { display: flex; gap: 6px; margin-bottom: 10px; border-bottom: 1px solid var(--border); padding-bottom: 8px; }
  .sub-tab { background: transparent; border-color: transparent; color: var(--muted); padding: 5px 10px; }
  .sub-tab.active { background: var(--panel-2); border-color: var(--border); color: var(--text); }

  .banner {
    padding: 9px 12px; border-radius: 9px; font-size: 12.5px; margin-bottom: 10px;
    background: rgba(56, 189, 248, 0.11); border: 1px solid rgba(56, 189, 248, 0.3); color: #bae6fd;
  }
  .banner.err { background: rgba(248, 113, 113, 0.12); border-color: rgba(248, 113, 113, 0.35); color: #fecaca; }
  .empty { text-align: center; color: var(--muted); padding: 28px 14px; font-size: 13px; }
  .pager { display: flex; align-items: center; justify-content: space-between; margin-top: 12px; font-size: 12px; color: var(--muted); }

  /* Toast */
  #toast {
    position: fixed; right: 20px; bottom: 20px; max-width: 420px; z-index: 99;
    padding: 11px 14px; border-radius: 10px; background: #1e293b; border: 1px solid rgba(255,255,255,0.18);
    color: #fff; font-size: 13px; box-shadow: 0 12px 30px rgba(0,0,0,0.45);
    display: none;
  }

  /* Modal */
  #modalOverlay {
    position: fixed; inset: 0; background: rgba(0,0,0,0.65); z-index: 90;
    display: none; align-items: center; justify-content: center; padding: 20px;
  }
  #modalOverlay.open { display: flex; }
  .modal {
    width: 100%; max-width: 660px; max-height: 82vh; overflow: auto;
    background: var(--panel); border: 1px solid var(--border); border-radius: 14px; padding: 18px;
  }
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div class="brand">
      <div class="flag" aria-hidden="true"><span></span></div>
      <div>
        <h1>Norwegian Artists → Lidarr</h1>
        <p id="libraryHint">Search Norwegian artists on MusicBrainz, add to your Lidarr library, and monitor downloads live</p>
      </div>
    </div>
    <div class="hdr-actions">
      <span class="pill" id="connPill"><span class="dot" id="connDot"></span><span id="connText">Checking Lidarr…</span></span>
      <span class="pill" id="aiPill" style="cursor:pointer" onclick="toggleSettings(true)" title="Configure AI Discovery Model"><span class="dot" id="aiDot"></span><span id="aiPillText">AI Model</span></span>
      <button id="btnEchoScan" style="display:none" onclick="triggerEchoScan()">↻ Scan Echo Library</button>
      <button onclick="toggleSettings()">⚙ Settings</button>
    </div>
  </header>

  <section id="settingsPanel">
    <div class="card-title" style="margin-bottom:10px">
      <span>Lidarr &amp; Music Library Settings</span>
      <button class="sm" onclick="toggleSettings(false)">Close</button>
    </div>
    <div class="settings-grid">
      <div class="field">
        <label>Lidarr URL</label>
        <input id="cfgUrl" placeholder="http://192.168.1.50:8686" />
      </div>
      <div class="field">
        <label>Lidarr API Key <span id="cfgKeyHint" style="color:#6ee7b7"></span></label>
        <input id="cfgKey" type="password" placeholder="Paste API key from Lidarr → Settings → General" />
      </div>
      <div class="field">
        <label>Target Music Library (Lidarr Root Folder)</label>
        <select id="cfgRoot"></select>
        <div class="hint">Uses the exact same root folder as the rest of your music library</div>
      </div>
      <div class="field">
        <label>Quality Profile</label>
        <select id="cfgQuality"></select>
      </div>
      <div class="field">
        <label>Metadata Profile</label>
        <select id="cfgMeta"></select>
      </div>
      <div class="field">
        <label>Default Lidarr Tag (optional)</label>
        <input id="cfgTag" placeholder="norwegian" />
        <div class="hint">Tags added artists in Lidarr without changing their library folder</div>
      </div>
      <div class="field">
        <label>My Echo Server URL (optional)</label>
        <input id="cfgEchoUrl" placeholder="http://192.168.1.50:48721" />
        <div class="hint">Auto-nudges Echo to index new imports into your library</div>
      </div>
      <div class="field">
        <label>My Echo Pairing PIN <span id="cfgPinHint" style="color:#6ee7b7"></span></label>
        <input id="cfgEchoPin" type="password" placeholder="6-digit PIN" />
      </div>
    </div>

    <div class="settings-section-title">✨ AI Discovery Model (Finds Norwegian Artists &amp; Auto-Starts Lidarr Searches)</div>
    <div class="settings-grid">
      <div class="field">
        <label>AI Provider</label>
        <select id="cfgAiProvider" onchange="onAiProviderChange()">
          <option value="gemini">Google Gemini (Recommended)</option>
          <option value="openai">OpenAI / OpenAI-Compatible</option>
          <option value="ollama">Ollama (Local — No API Key)</option>
        </select>
      </div>
      <div class="field">
        <label>Model Name</label>
        <input id="cfgAiModel" placeholder="gemini-2.5-flash" />
        <div class="hint" id="cfgAiModelHint">e.g. gemini-2.5-flash, gemini-2.5-pro, gpt-4o-mini, llama3.2</div>
      </div>
      <div class="field">
        <label>AI API Key <span id="cfgAiKeyHint" style="color:#6ee7b7"></span></label>
        <input id="cfgAiKey" type="password" placeholder="Paste Gemini or OpenAI API key (optional for Ollama)" />
      </div>
      <div class="field">
        <label>Custom Base URL (optional)</label>
        <input id="cfgAiBaseUrl" placeholder="Leave blank for default, or http://127.0.0.1:11434 for Ollama" />
      </div>
    </div>
    <div class="settings-footer">
      <label style="display:flex;align-items:center;gap:7px;font-size:12.5px;color:var(--muted)">
        <input type="checkbox" id="cfgAutoNudge" checked /> Auto-nudge Echo Server when tracked Norwegian artists import new tracks
      </label>
      <div style="display:flex;gap:8px;flex-wrap:wrap">
        <button onclick="testAiModel()">✨ Test AI Model</button>
        <button onclick="saveAndTestSettings(true)" class="primary">Save &amp; Test Connection</button>
        <button onclick="syncTagged()">Import ‘norwegian’ Tagged from Lidarr</button>
      </div>
    </div>
  </section>

  <div class="grid">
    <!-- LEFT: AI Model Discovery + Manual MusicBrainz Search -->
    <section class="card">
      <div class="card-title">
        <span>1. Find Norwegian Artists</span>
        <div style="display:flex;gap:5px;align-items:center;flex-wrap:wrap">
          <button class="sm primary" id="modeTabSources" onclick="switchSearchMode('sources')">📚 Wikipedia &amp; Spotify</button>
          <button class="sm" id="modeTabAI" onclick="switchSearchMode('ai')">✨ AI Model</button>
          <button class="sm" id="modeTabManual" onclick="switchSearchMode('manual')">🔍 Manual</button>
        </div>
      </div>

      <!-- WIKIPEDIA & SPOTIFY ZERO-KEY SOURCES PANEL -->
      <div id="sourcesSearchPanel">
        <div style="font-size:12px;font-weight:650;color:var(--accent);margin-bottom:6px">🇳🇴 Norwegian Wikipedia Categories (no.wikipedia.org — no API key needed)</div>
        <div class="chips" id="wikiCatChips" style="margin-top:0">
          <button type="button" class="chip active" data-cat="Kategori:Norske sangere">Norske sangere</button>
          <button type="button" class="chip active" data-cat="Kategori:Norske musikkgrupper">Norske musikkgrupper</button>
          <button type="button" class="chip active" data-cat="Kategori:Norske popgrupper">Norske popgrupper</button>
          <button type="button" class="chip" data-cat="Kategori:Norske rockegrupper">Norske rockegrupper</button>
          <button type="button" class="chip" data-cat="Kategori:Norske visesangere">Norske visesangere</button>
          <button type="button" class="chip" data-cat="Kategori:Norske visegrupper">Norske visegrupper</button>
          <button type="button" class="chip" data-cat="Kategori:Norske hiphopgrupper">Norske hiphopgrupper</button>
          <button type="button" class="chip" data-cat="Kategori:Norske rappere">Norske rappere</button>
          <button type="button" class="chip" data-cat="Kategori:Norske countryband">Norske countryband</button>
          <button type="button" class="chip" data-cat="Kategori:Norske danseband">Norske danseband</button>
          <button type="button" class="chip" data-cat="Kategori:Norske bluesgrupper">Norske bluesgrupper</button>
          <button type="button" class="chip" data-cat="Kategori:Norske jazzgrupper">Norske jazzgrupper</button>
          <button type="button" class="chip" data-cat="Kategori:Norske punkband">Norske punkband</button>
          <button type="button" class="chip" data-cat="Kategori:Norske prog-rock-band">Norske prog-rock-band</button>
        </div>
        <div class="search-row" style="margin-bottom:8px">
          <input id="wikiCustomCat" placeholder="Optional extra no.wikipedia.org/wiki/Kategori:... URL(s)" />
          <input id="wikiNameFilter" placeholder="Filter by name (optional)" style="flex:0 1 165px" />
        </div>
        <div class="ai-controls" style="margin-top:4px">
          <label style="font-size:12px;color:var(--muted);display:flex;align-items:center;gap:5px">
            Batch:
            <select id="wikiLimit" style="padding:4px 8px;font-size:12px">
              <option value="15">15 new artists</option>
              <option value="30" selected>30 new artists</option>
              <option value="60">60 new artists</option>
              <option value="120">120 new artists</option>
            </select>
          </label>
          <label style="font-size:12px;color:var(--muted);display:flex;align-items:center;gap:5px">
            <input type="checkbox" id="wikiSubcats" /> Include subcategories
          </label>
          <label style="font-size:12px;color:var(--muted);display:flex;align-items:center;gap:5px">
            <input type="checkbox" id="wikiExcludeExisting" checked /> Skip artists already in Lidarr
          </label>
        </div>
        <div class="ai-actions">
          <button type="button" class="primary" id="btnWikiFetch" onclick="startWikipediaImport(false)">📚 Fetch from Wikipedia</button>
          <button type="button" class="good" id="btnWikiFetchAndAdd" onclick="startWikipediaImport(true)">🚀 Fetch &amp; Start Lidarr Searches</button>
        </div>

        <div style="font-size:12px;font-weight:650;color:#6ee7b7;margin:14px 0 6px;padding-top:12px;border-top:1px solid var(--border)">🎧 Spotify Public Playlist → Artists (no API key needed)</div>
        <div class="search-row">
          <input id="spotifyPlaylistUrl" value="https://open.spotify.com/playlist/6KvurbFc68DTA8gO4tOZsi" placeholder="Paste any public Spotify playlist URL (https://open.spotify.com/playlist/...)" />
        </div>
        <div class="ai-actions">
          <button type="button" class="primary" id="btnSpotifyFetch" onclick="startSpotifyImport(false)">🎧 Extract Playlist Artists</button>
          <button type="button" class="good" id="btnSpotifyFetchAndAdd" onclick="startSpotifyImport(true)">🚀 Extract &amp; Start Lidarr Searches</button>
        </div>

        <div style="font-size:12px;font-weight:650;color:#fde68a;margin:14px 0 6px;padding-top:12px;border-top:1px solid var(--border)">📰 Article / Encyclopedia URL (NRK, Store norske leksikon, etc.)</div>
        <div class="chips" id="webPresetChips" style="margin:0 0 6px">
          <button type="button" class="chip active" data-url="https://www.nrk.no/kultur/tidenes-beste-norske-band_artist-1.1451178">NRK: Tidenes beste norske band</button>
          <button type="button" class="chip" data-url="https://snl.no/.taxonomy/10420">SNL: Norsk pop og rock (240+)</button>
          <button type="button" class="chip" data-url="https://www.lifeinnorway.net/famous-norwegian-bands/">Life in Norway: Famous Bands</button>
        </div>
        <div class="search-row">
          <input id="webArticleUrl" value="https://www.nrk.no/kultur/tidenes-beste-norske-band_artist-1.1451178" placeholder="Paste an NRK, SNL (.taxonomy), or ranked article URL" />
        </div>
        <div class="ai-actions">
          <button type="button" class="primary" id="btnWebFetch" onclick="startWebpageImport(false)">📰 Extract Artists from URL</button>
          <button type="button" class="good" id="btnWebFetchAndAdd" onclick="startWebpageImport(true)">🚀 Extract &amp; Start Lidarr Searches</button>
        </div>

        <div style="font-size:12px;font-weight:650;color:#cbd5e1;margin:14px 0 6px;padding-top:12px;border-top:1px solid var(--border)">📋 Paste Artist Names (e.g. copied from AllMusic or any list)</div>
        <textarea id="pasteArtistList" style="min-height:54px" placeholder="Paste artist names (one per line or comma-separated) — e.g. copied from AllMusic Norway birthplace list…"></textarea>
        <div class="ai-actions">
          <button type="button" class="primary" id="btnPasteFetch" onclick="startPasteImport(false)">📋 Verify List</button>
          <button type="button" class="good" id="btnPasteFetchAndAdd" onclick="startPasteImport(true)">🚀 Verify &amp; Start Lidarr Searches</button>
        </div>
      </div>

      <!-- AI MODEL DISCOVERY PANEL -->
      <div id="aiSearchPanel" style="display:none">
        <textarea id="aiCriteria" placeholder="Describe what Norwegian artists you want the AI model to find and search in Lidarr…&#10;Example: Classic Norwegian rock & viser bands from the 80s–2000s (Vamp, DumDum Boys, deLillos, Åge Aleksandersen style) with a Norwegian audience, skip black metal."></textarea>

        <div class="chips" id="aiPresetChips">
          <button type="button" class="chip" data-prompt="Classic Norwegian rock & viser legends from the 1980s–2010s (similar to DumDum Boys, deLillos, Vamp, CC Cowboys, Di Derre, Åge Aleksandersen, Jokke & Valentinerne).">Classic Norsk Rock</button>
          <button type="button" class="chip" data-prompt="Popular Norwegian pop & radio hitmakers singing in Norwegian or popular in Norway (e.g. Astrid S, Dagny, Gabrielle, Chris Holsten, Sondre Justad, Ina Wroldsen, Ramon, Emma Steinbakken).">Norsk Pop &amp; Hits</button>
          <button type="button" class="chip" data-prompt="Norwegian viser, folk, and acoustic singer-songwriters (e.g. Odd Nordstoga, Hellbillies, Kari Bremnes, Bjørn Eidsvåg, Jan Eggum, Lillebjørn Nilsen, Stein Torleif Bjella, Moddi).">Viser &amp; Folk</button>
          <button type="button" class="chip" data-prompt="Norwegian hip-hop, rap, and urban R&B artists (e.g. Karpe, Klovner i Kamp, Lars Vaular, Cezinando, Arif, Unge Ferrari, Kamelen, Marstein, Undergrunn).">Norsk Hip-Hop</button>
          <button type="button" class="chip" data-prompt="Trønderrock and Norwegian festive rock bands (e.g. Åge Aleksandersen, D.D.E., Sie Gubba, Rotlaus, Stage Dolls, TNT, Tre Små Kinesere, Prudence).">Trønderrock &amp; Fest</button>
          <button type="button" class="chip" data-prompt="Bergen Wave, Norwegian indie, dream-pop, and alternative artists (e.g. Kings of Convenience, Sondre Lerche, Kakkmaddafakka, Highasakite, Susanne Sundfør, Girl in Red, Boy Pablo).">Bergen Wave / Indie</button>
          <button type="button" class="chip" data-prompt="Norwegian electronic, synth, and dance artists with strong international or Scandinavian appeal (e.g. Röyksopp, Todd Terje, Lindstrøm, Kygo, Alan Walker, Matoma, Seeb, Lemaitre).">Norsk Electronic</button>
          <button type="button" class="chip" data-prompt="Norwegian country, americana, and danseband favorites (e.g. Hellbillies, Vassendgutane, Ole Ivars, Dænsebændet, Staut, Torgeir & Kjendisene, Gunslingers).">Country / Danseband</button>
        </div>

        <div class="ai-controls">
          <label style="font-size:12px;color:var(--muted);display:flex;align-items:center;gap:5px">
            Find:
            <select id="aiCount" style="padding:4px 8px;font-size:12px">
              <option value="10">10 artists</option>
              <option value="15" selected>15 artists</option>
              <option value="25">25 artists</option>
              <option value="40">40 artists</option>
            </select>
          </label>
          <label style="font-size:12px;color:var(--muted);display:flex;align-items:center;gap:5px">
            Audience:
            <select id="aiAudience" style="padding:4px 8px;font-size:12px">
              <option value="any">Any audience</option>
              <option value="norwegian" selected>Norwegian audience (domestic)</option>
              <option value="international">International audience</option>
            </select>
          </label>
          <label style="font-size:12px;color:var(--muted);display:flex;align-items:center;gap:5px">
            <input type="checkbox" id="aiExcludeExisting" checked /> Skip artists already in Lidarr
          </label>
        </div>

        <div class="ai-actions">
          <button type="button" class="primary" id="btnAiDiscover" onclick="startAiDiscovery(false)">✨ Find Matching Artists</button>
          <button type="button" class="good" id="btnAiDiscoverAndAdd" onclick="startAiDiscovery(true)">🚀 Find &amp; Start Lidarr Searches</button>
        </div>
      </div>

      <div id="aiProgressBox" class="ai-progress-box" style="display:none">
        <div style="display:flex;justify-content:space-between;align-items:center;gap:8px">
          <span id="aiProgressText">Starting discovery…</span>
          <div style="display:flex;align-items:center;gap:8px">
            <strong id="aiProgressPct">0%</strong>
            <button type="button" class="sm danger" id="btnAiCancel" onclick="cancelAiDiscovery()" style="display:none">Stop</button>
          </div>
        </div>
        <div class="progress-wrap"><div class="progress-bar" id="aiProgressBar" style="width:10%"></div></div>
      </div>

      <!-- MANUAL MUSICBRAINZ PANEL -->
      <div id="manualSearchPanel" style="display:none">
        <div style="display:flex;justify-content:flex-end;margin-bottom:8px">
          <label style="font-size:12px;font-weight:400;color:var(--muted);display:flex;align-items:center;gap:5px">
            <input type="checkbox" id="strictNorway" checked /> Strict Norway filter
          </label>
        </div>

        <form class="search-row" onsubmit="event.preventDefault(); runSearch(0);">
          <input id="searchInput" placeholder="Artist name (e.g. Kaizers Orchestra, Aurora, DumDum Boys, Karpe…)" autocomplete="off" />
          <select id="typeFilter" title="Artist type">
            <option value="">All types</option>
            <option value="group">Groups / Bands</option>
            <option value="person">Solo Artists</option>
          </select>
          <button type="submit" class="primary" id="btnSearch">Search</button>
        </form>

        <div class="chips" id="genreChips">
          <button class="chip active" data-genre="">All Norwegian</button>
          <button class="chip" data-genre="rock">Rock</button>
          <button class="chip" data-genre="pop">Pop</button>
          <button class="chip" data-genre="folk">Viser / Folk</button>
          <button class="chip" data-genre="hip-hop">Hip-Hop</button>
          <button class="chip" data-genre="electronic">Electronic</button>
          <button class="chip" data-genre="metal">Metal</button>
          <button class="chip" data-genre="jazz">Jazz</button>
          <button class="chip" data-genre="indie">Indie</button>
          <button class="chip" data-genre="punk">Punk</button>
          <button class="chip" data-genre="country">Country</button>
          <button class="chip" data-genre="dansband">Danseband</button>
        </div>
      </div>

      <div class="batch-bar" style="margin-top:10px">
        <div class="left">
          <label style="display:flex;align-items:center;gap:5px">
            <input type="checkbox" id="selectAllBox" onchange="toggleSelectAll(this.checked)" /> Select all
          </label>
          <select id="monitorMode" title="Albums to monitor on add" style="padding:4px 8px;font-size:12px">
            <option value="all">Monitor: All Albums</option>
            <option value="missing">Monitor: Missing Albums</option>
            <option value="future">Monitor: Future Only</option>
            <option value="first">Monitor: First Album</option>
            <option value="latest">Monitor: Latest Album</option>
          </select>
          <label style="display:flex;align-items:center;gap:4px;color:var(--muted)">
            <input type="checkbox" id="searchOnAdd" checked /> Search now
          </label>
        </div>
        <div class="right">
          <button class="sm primary" id="btnAddSelected" onclick="addSelected()" disabled>Add Selected (0)</button>
          <button class="sm good" id="btnAddAll" onclick="addAllNew()" disabled>Add All New (0)</button>
        </div>
      </div>

      <div id="searchBanner" class="banner" style="display:none"></div>
      <div id="searchResults" class="list">
        <div class="empty">Describe what Norwegian artists you want above (or pick a preset chip) and click <strong>✨ Find Matching Artists</strong> or <strong>🚀 Find &amp; Start Lidarr Searches</strong>.</div>
      </div>
      <div class="pager" id="searchPager" style="display:none">
        <span id="pagerInfo"></span>
        <div style="display:flex;gap:6px">
          <button class="sm" id="btnPrev" onclick="runSearch(Math.max(0, state.offset - state.limit))">← Prev</button>
          <button class="sm" id="btnNext" onclick="runSearch(state.offset + state.limit)">Next →</button>
        </div>
      </div>
    </section>

    <!-- RIGHT: Progression Monitor -->
    <section class="card">
      <div class="card-title">
        <span>2. Lidarr Progression Monitor</span>
        <div style="display:flex;gap:6px;align-items:center">
          <button class="sm" id="btnPausePoll" onclick="togglePolling()">Auto-refresh: ON</button>
          <button class="sm" onclick="refreshMonitor()">↻ Refresh</button>
        </div>
      </div>

      <div id="monitorError" class="banner err" style="display:none"></div>
      <div id="commandsBanner" class="banner" style="display:none"></div>

      <div class="stats-grid">
        <div class="stat"><div class="k">Tracked</div><div class="v" id="stTracked">0</div></div>
        <div class="stat"><div class="k">In Queue</div><div class="v" id="stQueue">0</div></div>
        <div class="stat"><div class="k">Imported</div><div class="v" id="stTracks">0 / 0</div></div>
        <div class="stat"><div class="k">Complete</div><div class="v" id="stPct">0%</div></div>
      </div>

      <div class="sub-tabs">
        <button class="sub-tab active" data-tab="artists" onclick="switchTab('artists')">Tracked Artists (<span id="cntArtists">0</span>)</button>
        <button class="sub-tab" data-tab="queue" onclick="switchTab('queue')">Live Queue (<span id="cntQueue">0</span>)</button>
        <button class="sub-tab" data-tab="history" onclick="switchTab('history')">Recent Imports (<span id="cntHist">0</span>)</button>
      </div>

      <div id="tab-artists" class="list">
        <div class="empty">Added Norwegian artists will appear here with live download &amp; import progress.</div>
      </div>
      <div id="tab-queue" class="list" style="display:none"></div>
      <div id="tab-history" class="list" style="display:none"></div>
    </section>
  </div>
</div>

<!-- Albums modal -->
<div id="modalOverlay" onclick="if(event.target===this) closeModal()">
  <div class="modal">
    <div class="card-title">
      <span id="modalTitle">Artist Albums</span>
      <button class="sm" onclick="closeModal()">Close</button>
    </div>
    <div id="modalBody" class="list"></div>
  </div>
</div>

<div id="toast"></div>

<script>
const state = {
  config: null,
  searchMode: "sources",
  genre: "",
  offset: 0,
  limit: 25,
  totalCount: 0,
  results: [],
  selected: new Set(),
  monitorTab: "artists",
  polling: true,
  pollTimer: null,
  busyBatch: false,
  aiJobId: null,
  aiPollTimer: null,
};

function esc(s) {
  return String(s == null ? "" : s)
    .replace(/&/g, "&amp;").replace(/</g, "&lt;")
    .replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

function fmtBytes(b) {
  const n = Number(b || 0);
  if (n <= 0) return "0 B";
  const units = ["B", "KB", "MB", "GB", "TB"];
  let i = 0, v = n;
  while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
  return v.toFixed(v >= 10 || i === 0 ? 0 : 1) + " " + units[i];
}

function showToast(msg, ms = 3600) {
  const el = document.getElementById("toast");
  el.textContent = msg;
  el.style.display = "block";
  clearTimeout(el._t);
  el._t = setTimeout(() => { el.style.display = "none"; }, ms);
}

async function api(url, opts = {}) {
  const res = await fetch(url, {
    headers: { "Content-Type": "application/json" },
    ...opts,
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
  return data;
}

function toggleSettings(force) {
  const p = document.getElementById("settingsPanel");
  const open = force !== undefined ? force : !p.classList.contains("open");
  p.classList.toggle("open", open);
}

function populateSelect(el, items, selectedVal, labelFn, valFn) {
  el.innerHTML = "";
  if (!items || !items.length) {
    el.innerHTML = `<option value="">— Connect Lidarr first —</option>`;
    return;
  }
  for (const it of items) {
    const opt = document.createElement("option");
    opt.value = valFn(it);
    opt.textContent = labelFn(it);
    if (String(opt.value) === String(selectedVal ?? "")) opt.selected = true;
    el.appendChild(opt);
  }
}

function updateAiPill(cfg) {
  const dot = document.getElementById("aiDot");
  const txt = document.getElementById("aiPillText");
  if (!cfg) return;
  const prov = (cfg.aiProvider || "gemini").toUpperCase();
  const mdl = cfg.aiModel || "gemini-2.5-flash";
  if (cfg.aiConfigured) {
    dot.className = "dot ok";
    txt.textContent = `AI: ${prov} (${mdl})`;
  } else {
    dot.className = "dot warn";
    txt.textContent = `Configure AI Model`;
  }
}

function onAiProviderChange() {
  const prov = document.getElementById("cfgAiProvider").value;
  const modelEl = document.getElementById("cfgAiModel");
  const baseEl = document.getElementById("cfgAiBaseUrl");
  const defaults = { gemini: "gemini-2.5-flash", openai: "gpt-4o-mini", ollama: "llama3.2" };
  if (!modelEl.value.trim() || Object.values(defaults).includes(modelEl.value.trim())) {
    modelEl.value = defaults[prov] || "gemini-2.5-flash";
  }
  if (prov === "ollama" && !baseEl.value.trim()) {
    baseEl.value = "http://127.0.0.1:11434";
  } else if (prov !== "ollama" && baseEl.value.trim() === "http://127.0.0.1:11434") {
    baseEl.value = "";
  }
}

function switchSearchMode(mode) {
  state.searchMode = (mode === "manual" || mode === "ai" || mode === "sources") ? mode : "sources";
  document.getElementById("sourcesSearchPanel").style.display = state.searchMode === "sources" ? "block" : "none";
  document.getElementById("aiSearchPanel").style.display = state.searchMode === "ai" ? "block" : "none";
  document.getElementById("manualSearchPanel").style.display = state.searchMode === "manual" ? "block" : "none";
  document.getElementById("modeTabSources").classList.toggle("primary", state.searchMode === "sources");
  document.getElementById("modeTabAI").classList.toggle("primary", state.searchMode === "ai");
  document.getElementById("modeTabManual").classList.toggle("primary", state.searchMode === "manual");
  document.getElementById("searchPager").style.display = (state.searchMode === "manual" && state.results.length) ? "flex" : "none";
}

async function testAiModel() {
  const payload = {
    aiProvider: document.getElementById("cfgAiProvider").value,
    aiModel: document.getElementById("cfgAiModel").value.trim(),
    aiBaseUrl: document.getElementById("cfgAiBaseUrl").value.trim(),
  };
  const keyVal = document.getElementById("cfgAiKey").value.trim();
  if (keyVal) payload.aiApiKey = keyVal;
  try {
    showToast(`Testing ${payload.aiProvider.toUpperCase()} (${payload.aiModel || "default"})…`);
    const res = await api("/api/ai/test", { method: "POST", body: JSON.stringify(payload) });
    showToast(`✓ AI model ready: ${res.provider.toUpperCase()} (${res.model})`, 4500);
  } catch (e) {
    showToast("AI test failed: " + e.message, 6000);
  }
}

async function loadConfigAndTest() {
  try {
    const cfg = await api("/api/config");
    state.config = cfg;
    document.getElementById("cfgUrl").value = cfg.lidarrUrl || "";
    document.getElementById("cfgKeyHint").textContent = cfg.hasLidarrApiKey ? `(saved: ${cfg.lidarrApiKeyMask})` : "";
    document.getElementById("cfgTag").value = cfg.lidarrTag || "norwegian";
    document.getElementById("cfgEchoUrl").value = cfg.echoServerUrl || "";
    document.getElementById("cfgPinHint").textContent = cfg.hasEchoServerPin ? `(saved: ${cfg.echoServerPinMask})` : "";
    document.getElementById("cfgAutoNudge").checked = cfg.autoNudgeEcho !== false;
    document.getElementById("cfgAiProvider").value = cfg.aiProvider || "gemini";
    document.getElementById("cfgAiModel").value = cfg.aiModel || "gemini-2.5-flash";
    document.getElementById("cfgAiKeyHint").textContent = cfg.hasAiApiKey ? `(saved: ${cfg.aiApiKeyMask})` : "";
    document.getElementById("cfgAiBaseUrl").value = cfg.aiBaseUrl || "";
    document.getElementById("monitorMode").value = cfg.monitorMode || "all";
    document.getElementById("searchOnAdd").checked = cfg.searchOnAdd !== false;
    document.getElementById("btnEchoScan").style.display = (cfg.echoServerUrl && cfg.hasEchoServerPin) ? "inline-block" : "none";
    updateAiPill(cfg);

    if (!cfg.configured) {
      setConnPill("warn", "Configure Lidarr");
      toggleSettings(true);
      return;
    }
    await testLidarrConnection(false);
  } catch (e) {
    setConnPill("err", e.message);
  }
}

function setConnPill(kind, text) {
  const dot = document.getElementById("connDot");
  dot.className = "dot " + (kind || "");
  document.getElementById("connText").textContent = text;
}

async function testLidarrConnection(notify = true) {
  try {
    const bundle = await api("/api/lidarr/test");
    state.config = bundle.config;
    populateSelect(
      document.getElementById("cfgRoot"),
      bundle.rootFolders,
      bundle.config.rootFolderPath,
      rf => `${rf.path}${rf.freeSpace ? " (" + fmtBytes(rf.freeSpace) + " free)" : ""}`,
      rf => rf.path
    );
    populateSelect(
      document.getElementById("cfgQuality"),
      bundle.qualityProfiles,
      bundle.config.qualityProfileId,
      qp => qp.name,
      qp => qp.id
    );
    populateSelect(
      document.getElementById("cfgMeta"),
      bundle.metadataProfiles,
      bundle.config.metadataProfileId,
      mp => mp.name,
      mp => mp.id
    );
    setConnPill("ok", `Lidarr v${bundle.version || "?"} • ${bundle.config.rootFolderPath || "no root folder"}`);
    if (bundle.config.rootFolderPath) {
      document.getElementById("libraryHint").textContent =
        `Adding to shared music library: ${bundle.config.rootFolderPath}`;
    }
    if (notify) showToast(`Connected to Lidarr v${bundle.version}`);
    refreshMonitor();
  } catch (e) {
    setConnPill("err", "Lidarr offline / error");
    if (notify) showToast("Connection error: " + e.message, 5000);
  }
}

async function saveAndTestSettings() {
  const payload = {
    lidarrUrl: document.getElementById("cfgUrl").value.trim(),
    rootFolderPath: document.getElementById("cfgRoot").value,
    qualityProfileId: document.getElementById("cfgQuality").value,
    metadataProfileId: document.getElementById("cfgMeta").value,
    lidarrTag: document.getElementById("cfgTag").value.trim(),
    echoServerUrl: document.getElementById("cfgEchoUrl").value.trim(),
    autoNudgeEcho: document.getElementById("cfgAutoNudge").checked,
    monitorMode: document.getElementById("monitorMode").value,
    searchOnAdd: document.getElementById("searchOnAdd").checked,
    aiProvider: document.getElementById("cfgAiProvider").value,
    aiModel: document.getElementById("cfgAiModel").value.trim(),
    aiBaseUrl: document.getElementById("cfgAiBaseUrl").value.trim(),
  };
  const keyVal = document.getElementById("cfgKey").value.trim();
  if (keyVal) payload.lidarrApiKey = keyVal;
  const pinVal = document.getElementById("cfgEchoPin").value.trim();
  if (pinVal) payload.echoServerPin = pinVal;
  const aiKeyVal = document.getElementById("cfgAiKey").value.trim();
  if (aiKeyVal) payload.aiApiKey = aiKeyVal;

  try {
    const res = await api("/api/config", { method: "POST", body: JSON.stringify(payload) });
    document.getElementById("cfgKey").value = "";
    document.getElementById("cfgEchoPin").value = "";
    document.getElementById("cfgAiKey").value = "";
    state.config = res.config;
    document.getElementById("cfgKeyHint").textContent = res.config.hasLidarrApiKey ? `(saved: ${res.config.lidarrApiKeyMask})` : "";
    document.getElementById("cfgPinHint").textContent = res.config.hasEchoServerPin ? `(saved: ${res.config.echoServerPinMask})` : "";
    document.getElementById("cfgAiKeyHint").textContent = res.config.hasAiApiKey ? `(saved: ${res.config.aiApiKeyMask})` : "";
    document.getElementById("btnEchoScan").style.display = (res.config.echoServerUrl && res.config.hasEchoServerPin) ? "inline-block" : "none";
    updateAiPill(res.config);
    if (res.config.configured) {
      await testLidarrConnection(true);
    } else {
      showToast("Settings saved!");
    }
  } catch (e) {
    showToast("Failed to save: " + e.message, 4500);
  }
}

// Wikipedia category multi-select chips
document.getElementById("wikiCatChips").addEventListener("click", (ev) => {
  const btn = ev.target.closest(".chip");
  if (!btn) return;
  btn.classList.toggle("active");
});

// Web article / SNL preset chips
document.getElementById("webPresetChips").addEventListener("click", (ev) => {
  const btn = ev.target.closest(".chip");
  if (!btn) return;
  document.querySelectorAll("#webPresetChips .chip").forEach(c => c.classList.remove("active"));
  btn.classList.add("active");
  document.getElementById("webArticleUrl").value = btn.dataset.url || "";
});

// AI preset chips
document.getElementById("aiPresetChips").addEventListener("click", (ev) => {
  const btn = ev.target.closest(".chip");
  if (!btn) return;
  document.querySelectorAll("#aiPresetChips .chip").forEach(c => c.classList.remove("active"));
  btn.classList.add("active");
  document.getElementById("aiCriteria").value = btn.dataset.prompt || "";
});

function setAiBusy(busy) {
  ["btnAiDiscover", "btnAiDiscoverAndAdd", "btnWikiFetch", "btnWikiFetchAndAdd", "btnSpotifyFetch", "btnSpotifyFetchAndAdd", "btnWebFetch", "btnWebFetchAndAdd", "btnPasteFetch", "btnPasteFetchAndAdd"].forEach(id => {
    const el = document.getElementById(id);
    if (el) el.disabled = busy;
  });
  document.getElementById("btnAiCancel").style.display = busy ? "inline-block" : "none";
}

async function _launchDiscoveryJob(endpoint, payload, startMsg) {
  clearInterval(state.aiPollTimer);
  setAiBusy(true);
  state.results = [];
  state.selected.clear();
  document.getElementById("selectAllBox").checked = false;
  document.getElementById("searchPager").style.display = "none";
  document.getElementById("searchBanner").style.display = "none";
  document.getElementById("aiProgressBox").style.display = "block";
  document.getElementById("aiProgressText").textContent = startMsg;
  document.getElementById("aiProgressPct").textContent = "…";
  document.getElementById("aiProgressBar").style.width = "12%";
  document.getElementById("searchResults").innerHTML = `<div class="empty">${esc(startMsg)}</div>`;

  try {
    const job = await api(endpoint, { method: "POST", body: JSON.stringify(payload) });
    state.aiJobId = job.id;
    applyAiJobState(job);
    state.aiPollTimer = setInterval(pollAiJob, 1000);
  } catch (e) {
    setAiBusy(false);
    document.getElementById("aiProgressBox").style.display = "none";
    document.getElementById("searchResults").innerHTML = `<div class="banner err">${esc(e.message)}</div>`;
    showToast(e.message, 5500);
  }
}

async function startWikipediaImport(autoAdd) {
  const cats = Array.from(document.querySelectorAll("#wikiCatChips .chip.active")).map(b => b.dataset.cat).filter(Boolean);
  const custom = document.getElementById("wikiCustomCat").value.trim();
  if (custom) {
    custom.split(/[\n,]+/).map(s => s.trim()).filter(Boolean).forEach(c => cats.push(c));
  }
  if (!cats.length) {
    showToast("Select at least one Norwegian Wikipedia category chip or paste a Kategori: URL.", 4500);
    return;
  }
  await _launchDiscoveryJob(
    "/api/sources/wikipedia",
    {
      categories: cats,
      includeSubcats: document.getElementById("wikiSubcats").checked,
      nameFilter: document.getElementById("wikiNameFilter").value.trim(),
      limit: Number(document.getElementById("wikiLimit").value || 30),
      excludeExisting: document.getElementById("wikiExcludeExisting").checked,
      autoAdd: !!autoAdd,
      monitorMode: document.getElementById("monitorMode").value,
      searchMissing: document.getElementById("searchOnAdd").checked,
    },
    "Fetching Norwegian artists from no.wikipedia.org…"
  );
}

async function startSpotifyImport(autoAdd) {
  const raw = document.getElementById("spotifyPlaylistUrl").value.trim();
  if (!raw) {
    showToast("Paste a public Spotify playlist URL first.", 4500);
    return;
  }
  await _launchDiscoveryJob(
    "/api/sources/spotify",
    {
      playlistUrls: raw,
      limit: 100,
      excludeExisting: document.getElementById("wikiExcludeExisting").checked,
      autoAdd: !!autoAdd,
      monitorMode: document.getElementById("monitorMode").value,
      searchMissing: document.getElementById("searchOnAdd").checked,
    },
    "Extracting artists from Spotify playlist…"
  );
}

async function startPasteImport(autoAdd) {
  const raw = document.getElementById("pasteArtistList").value.trim();
  if (!raw) {
    showToast("Paste at least one artist name first.", 4500);
    return;
  }
  await _launchDiscoveryJob(
    "/api/sources/paste",
    {
      text: raw,
      limit: 150,
      excludeExisting: document.getElementById("wikiExcludeExisting").checked,
      autoAdd: !!autoAdd,
      monitorMode: document.getElementById("monitorMode").value,
      searchMissing: document.getElementById("searchOnAdd").checked,
    },
    "Verifying pasted artist list on MusicBrainz…"
  );
}

async function startWebpageImport(autoAdd) {
  const url = document.getElementById("webArticleUrl").value.trim();
  if (!url) {
    showToast("Paste a web article URL first (e.g. NRK).", 4500);
    return;
  }
  await _launchDiscoveryJob(
    "/api/sources/webpage",
    {
      url,
      limit: 100,
      excludeExisting: document.getElementById("wikiExcludeExisting").checked,
      autoAdd: !!autoAdd,
      monitorMode: document.getElementById("monitorMode").value,
      searchMissing: document.getElementById("searchOnAdd").checked,
    },
    "Extracting ranked Norwegian artists from article URL…"
  );
}

async function startAiDiscovery(autoAdd) {
  if (!state.config || !state.config.aiConfigured) {
    toggleSettings(true);
    showToast("Add your Gemini / OpenAI API key (or choose local Ollama) in ⚙ Settings first.", 5500);
    return;
  }
  const criteria = document.getElementById("aiCriteria").value.trim() || "Essential Norwegian artists across classic rock, pop, and viser";
  await _launchDiscoveryJob(
    "/api/ai/discover",
    {
      criteria,
      count: Number(document.getElementById("aiCount").value || 15),
      audienceFocus: document.getElementById("aiAudience").value || "any",
      excludeExisting: document.getElementById("aiExcludeExisting").checked,
      autoAdd: !!autoAdd,
      monitorMode: document.getElementById("monitorMode").value,
      searchMissing: document.getElementById("searchOnAdd").checked,
    },
    `Contacting ${state.config.aiProvider.toUpperCase()} (${state.config.aiModel})…`
  );
}

async function pollAiJob() {
  if (!state.aiJobId) return;
  try {
    const job = await api(`/api/ai/jobs/${encodeURIComponent(state.aiJobId)}`);
    applyAiJobState(job);
    if (job.status !== "running") {
      clearInterval(state.aiPollTimer);
      state.aiPollTimer = null;
      setAiBusy(false);
      if (job.autoAdd && job.addedCount > 0) {
        refreshMonitor();
      }
    }
  } catch (e) {
    clearInterval(state.aiPollTimer);
    state.aiPollTimer = null;
    setAiBusy(false);
  }
}

async function cancelAiDiscovery() {
  if (!state.aiJobId) return;
  try {
    await api(`/api/ai/jobs/${encodeURIComponent(state.aiJobId)}/cancel`, { method: "POST", body: "{}" });
    showToast("Cancelling AI discovery…");
  } catch (e) {}
}

function applyAiJobState(job) {
  const box = document.getElementById("aiProgressBox");
  const txt = document.getElementById("aiProgressText");
  const pctEl = document.getElementById("aiProgressPct");
  const bar = document.getElementById("aiProgressBar");
  box.style.display = "block";
  txt.textContent = job.message || "";

  let pct = 15;
  if (job.status === "done") pct = 100;
  else if (job.totalSuggested > 0) {
    pct = Math.min(98, Math.max(15, Math.round((job.resolvedCount / job.totalSuggested) * 100)));
  }
  pctEl.textContent = job.status === "error" ? "ERR" : `${pct}%`;
  bar.style.width = `${pct}%`;
  bar.className = "progress-bar " + (job.status === "done" ? "done" : (job.status === "error" ? "err" : ""));

  if (job.status === "error") {
    document.getElementById("searchResults").innerHTML = `<div class="banner err">${esc(job.error || job.message)}</div>`;
    return;
  }

  state.results = job.artists || [];
  state.totalCount = state.results.length;
  state.offset = 0;
  if (state.results.length || job.status !== "running") {
    renderSearchResults();
  }
  if (job.autoAdd && job.addedCount > 0) {
    refreshMonitor();
  }
}

// Genre chip clicks
document.getElementById("genreChips").addEventListener("click", (ev) => {
  const btn = ev.target.closest(".chip");
  if (!btn) return;
  document.querySelectorAll("#genreChips .chip").forEach(c => c.classList.remove("active"));
  btn.classList.add("active");
  state.genre = btn.dataset.genre || "";
  runSearch(0);
});

async function runSearch(offset = 0) {
  const q = document.getElementById("searchInput").value.trim();
  const type = document.getElementById("typeFilter").value;
  const strict = document.getElementById("strictNorway").checked ? "1" : "0";
  const btn = document.getElementById("btnSearch");
  btn.disabled = true;
  btn.textContent = "Searching…";
  document.getElementById("searchResults").innerHTML = `<div class="empty">Searching MusicBrainz for Norwegian artists…</div>`;
  try {
    const qs = new URLSearchParams({
      q, genre: state.genre, type, strictNorway: strict,
      limit: String(state.limit), offset: String(offset),
    });
    const data = await api(`/api/search?${qs.toString()}`);
    state.results = data.artists || [];
    state.offset = data.offset || 0;
    state.totalCount = data.count || 0;
    state.selected.clear();
    document.getElementById("selectAllBox").checked = false;
    renderSearchResults();
  } catch (e) {
    document.getElementById("searchResults").innerHTML = `<div class="banner err">${esc(e.message)}</div>`;
  } finally {
    btn.disabled = false;
    btn.textContent = "Search";
  }
}

function updateBatchButtons() {
  const selCount = state.selected.size;
  const newCount = state.results.filter(a => !a.inLidarr).length;
  const btnSel = document.getElementById("btnAddSelected");
  const btnAll = document.getElementById("btnAddAll");
  btnSel.textContent = `Add Selected (${selCount})`;
  btnSel.disabled = state.busyBatch || selCount === 0;
  btnAll.textContent = `Add All New (${newCount})`;
  btnAll.disabled = state.busyBatch || newCount === 0;
}

function toggleSelect(mbid, checked) {
  if (checked) state.selected.add(mbid);
  else state.selected.delete(mbid);
  updateBatchButtons();
}

function toggleSelectAll(checked) {
  state.selected.clear();
  if (checked) {
    for (const a of state.results) {
      if (!a.inLidarr) state.selected.add(a.mbid);
    }
  }
  renderSearchResults();
}

function renderSearchResults() {
  const box = document.getElementById("searchResults");
  const pager = document.getElementById("searchPager");
  updateBatchButtons();

  if (!state.results.length) {
    box.innerHTML = `<div class="empty">No Norwegian artists matched this query. Try another spelling or uncheck <strong>Strict Norway filter</strong>.</div>`;
    pager.style.display = "none";
    return;
  }

  box.innerHTML = state.results.map(a => {
    const checked = state.selected.has(a.mbid) ? "checked" : "";
    let statusBadge = `<span class="badge b-muted">Not in Lidarr</span>`;
    let actionBtn = `<button class="sm primary" onclick="addSingle('${esc(a.mbid)}')">+ Add &amp; Search</button>`;
    if (a.addStatus === "added") {
      statusBadge = `<span class="badge b-ok">🚀 Added &amp; Searching</span>`;
      actionBtn = a.lidarrId ? `<button class="sm" onclick="triggerArtistSearch(${a.lidarrId}, '${esc(a.name)}')">Re-search</button>` : "";
    } else if (a.addStatus === "error") {
      statusBadge = `<span class="badge b-err" title="${esc(a.addMessage || "")}">Add Failed</span>`;
    } else if (a.inLidarr) {
      if (a.trackCount > 0 && a.percentOfTracks >= 99.5) {
        statusBadge = `<span class="badge b-ok">✓ In Library (${a.trackFileCount} tracks)</span>`;
        actionBtn = `<button class="sm" onclick="addSingle('${esc(a.mbid)}')">Track</button>`;
      } else {
        statusBadge = `<span class="badge b-dl">In Lidarr (${a.trackFileCount}/${a.trackCount || "?"})</span>`;
        actionBtn = `<button class="sm" onclick="addSingle('${esc(a.mbid)}')">Search &amp; Track</button>`;
      }
    }
    const audBadge = a.aiAudience ? `<span class="badge b-imp">Audience: ${esc(a.aiAudience)}</span>` : "";
    const metaParts = [a.type, a.origin, a.years].filter(Boolean).join(" • ");
    const tagsHtml = (a.tags || []).slice(0, 5).map(t => `<span class="tag">${esc(t)}</span>`).join("");
    const reasonHtml = a.aiReason ? `<div class="ai-reason">✨ ${esc(a.aiReason)}</div>` : "";
    return `
      <div class="artist-row">
        <div class="artist-left">
          <input type="checkbox" ${checked} onchange="toggleSelect('${esc(a.mbid)}', this.checked)" />
          <div class="artist-info">
            <div class="artist-name">
              <span>${esc(a.name)}</span>
              ${statusBadge}
              ${audBadge}
            </div>
            <div class="artist-meta">${esc(metaParts)}${a.disambiguation ? " — " + esc(a.disambiguation) : ""}</div>
            ${reasonHtml}
            ${tagsHtml ? `<div class="tags">${tagsHtml}</div>` : ""}
          </div>
        </div>
        <div style="flex-shrink:0">${actionBtn}</div>
      </div>
    `;
  }).join("");

  if (state.searchMode === "manual") {
    const start = state.offset + 1;
    const end = state.offset + state.results.length;
    document.getElementById("pagerInfo").textContent = `Showing ${start}–${end} of ${state.totalCount.toLocaleString()} Norwegian matches`;
    document.getElementById("btnPrev").disabled = state.offset <= 0;
    document.getElementById("btnNext").disabled = end >= state.totalCount;
    pager.style.display = "flex";
  } else {
    pager.style.display = "none";
  }
}

async function addSingle(mbid) {
  const art = state.results.find(a => a.mbid === mbid);
  if (!art) return;
  try {
    showToast(`Adding ${art.name} to Lidarr…`);
    const res = await api("/api/add", {
      method: "POST",
      body: JSON.stringify({
        mbid: art.mbid,
        name: art.name,
        origin: art.origin,
        disambiguation: art.disambiguation,
        tags: art.tags,
        monitorMode: document.getElementById("monitorMode").value,
        searchMissing: document.getElementById("searchOnAdd").checked,
      }),
    });
    art.inLidarr = true;
    art.lidarrId = res.lidarrId;
    art.isTracked = true;
    state.selected.delete(mbid);
    renderSearchResults();
    showToast(res.message || `Added ${art.name}`);
    refreshMonitor();
  } catch (e) {
    showToast("Add failed: " + e.message, 5000);
  }
}

async function runBatchAdd(items) {
  if (!items.length || state.busyBatch) return;
  state.busyBatch = true;
  updateBatchButtons();
  const banner = document.getElementById("searchBanner");
  banner.style.display = "block";
  banner.textContent = `Adding ${items.length} Norwegian artist(s) to Lidarr…`;
  try {
    const res = await api("/api/add-batch", {
      method: "POST",
      body: JSON.stringify({
        artists: items.map(a => ({
          mbid: a.mbid, name: a.name, origin: a.origin,
          disambiguation: a.disambiguation, tags: a.tags,
        })),
        monitorMode: document.getElementById("monitorMode").value,
        searchMissing: document.getElementById("searchOnAdd").checked,
      }),
    });
    for (const r of (res.results || [])) {
      if (r.ok) {
        const local = state.results.find(a => a.mbid === r.mbid);
        if (local) { local.inLidarr = true; local.isTracked = true; local.lidarrId = r.lidarrId; }
        state.selected.delete(r.mbid);
      }
    }
    banner.textContent = `Batch complete: ${res.added} added, ${res.alreadyExisted} already in Lidarr${res.errors ? `, ${res.errors} failed` : ""}. Monitoring progress →`;
    renderSearchResults();
    refreshMonitor();
  } catch (e) {
    banner.textContent = "Batch add failed: " + e.message;
  } finally {
    state.busyBatch = false;
    updateBatchButtons();
  }
}

function addSelected() {
  const items = state.results.filter(a => state.selected.has(a.mbid));
  runBatchAdd(items);
}

function addAllNew() {
  const items = state.results.filter(a => !a.inLidarr);
  runBatchAdd(items);
}

function switchTab(tab) {
  state.monitorTab = tab;
  document.querySelectorAll(".sub-tab").forEach(b => b.classList.toggle("active", b.dataset.tab === tab));
  ["artists", "queue", "history"].forEach(t => {
    document.getElementById("tab-" + t).style.display = (t === tab) ? "flex" : "none";
  });
}

function phaseBadge(phase) {
  const map = {
    complete: ["b-ok", "Complete"],
    downloading: ["b-dl", "Downloading"],
    importing: ["b-imp", "Importing"],
    searching: ["b-dl", "Searching"],
    queued: ["b-dl", "Queued"],
    partial: ["b-warn", "Partial"],
    warning: ["b-warn", "Warning"],
    failed: ["b-err", "Failed"],
    missing: ["b-muted", "Missing"],
    pending: ["b-muted", "Pending"],
    removed: ["b-err", "Removed"],
  };
  const [cls, label] = map[phase] || ["b-muted", phase || "Unknown"];
  return `<span class="badge ${cls}">${esc(label)}</span>`;
}

async function refreshMonitor() {
  try {
    const data = await api("/api/monitor");
    const errEl = document.getElementById("monitorError");
    if (data.error) {
      errEl.style.display = "block";
      errEl.textContent = data.error;
    } else {
      errEl.style.display = "none";
    }

    const cmdEl = document.getElementById("commandsBanner");
    if (data.commands && data.commands.length) {
      const names = data.commands.slice(0, 3).map(c => c.message || c.name).join(" • ");
      cmdEl.style.display = "block";
      cmdEl.textContent = `Lidarr active tasks (${data.commands.length}): ${names}`;
    } else {
      cmdEl.style.display = "none";
    }

    const s = data.summary || {};
    document.getElementById("stTracked").textContent = s.trackedCount || 0;
    document.getElementById("stQueue").textContent = s.activeDownloads || 0;
    document.getElementById("stTracks").textContent = `${s.totalTrackFiles || 0} / ${s.totalTracks || 0}`;
    document.getElementById("stPct").textContent = `${Math.round(s.overallPercent || 0)}%`;

    document.getElementById("cntArtists").textContent = (data.artists || []).length;
    document.getElementById("cntQueue").textContent = (data.queue || []).length;
    document.getElementById("cntHist").textContent = (data.history || []).length;

    renderTrackedArtists(data.artists || []);
    renderQueue(data.queue || []);
    renderHistory(data.history || []);
  } catch (e) {
    // Ignore transient poll errors silently unless visible
  }
}

function renderTrackedArtists(artists) {
  const el = document.getElementById("tab-artists");
  if (!artists.length) {
    el.innerHTML = `<div class="empty">No Norwegian artists tracked yet. Search on the left and click <strong>+ Add to Lidarr</strong> (or import tagged artists in Settings).</div>`;
    return;
  }
  el.innerHTML = artists.map(a => {
    const barCls = a.phase === "complete" ? "done" : (a.phase === "failed" ? "err" : (a.phase === "warning" ? "warn" : ""));
    const pct = Math.max(0, Math.min(100, a.liveProgress || a.percentOfTracks || 0));
    const disk = a.sizeOnDisk ? ` • ${fmtBytes(a.sizeOnDisk)}` : "";
    const actions = a.lidarrId
      ? `<button class="sm" onclick="triggerArtistSearch(${a.lidarrId}, '${esc(a.name)}')">Search</button>
         <button class="sm" onclick="openAlbums(${a.lidarrId}, '${esc(a.name)}')">Albums (${a.albumCount})</button>`
      : "";
    return `
      <div class="artist-row" style="flex-direction:column;align-items:stretch;gap:6px">
        <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:10px">
          <div style="min-width:0">
            <div class="artist-name">${esc(a.name)} ${phaseBadge(a.phase)}</div>
            <div class="artist-meta">${esc(a.detail)}${disk}</div>
          </div>
          <div style="display:flex;gap:5px;flex-shrink:0;flex-wrap:wrap">
            ${actions}
            <button class="sm danger" title="Stop tracking in this UI (keeps artist in Lidarr)" onclick="untrackArtist('${esc(a.mbid)}')">✕</button>
          </div>
        </div>
        <div class="progress-wrap"><div class="progress-bar ${barCls}" style="width:${pct}%"></div></div>
      </div>
    `;
  }).join("");
}

function renderQueue(queue) {
  const el = document.getElementById("tab-queue");
  if (!queue.length) {
    el.innerHTML = `<div class="empty">Lidarr download queue is empty right now.</div>`;
    return;
  }
  el.innerHTML = queue.map(q => `
    <div class="artist-row" style="flex-direction:column;align-items:stretch;gap:5px">
      <div style="display:flex;justify-content:space-between;gap:8px">
        <div>
          <div class="artist-name">${esc(q.artistName || "Unknown")} — ${esc(q.albumTitle || q.title)} ${phaseBadge(q.phase)}</div>
          <div class="artist-meta">
            ${esc(q.quality || q.protocol || "")}
            ${q.downloadClient ? " • " + esc(q.downloadClient) : ""}
            • ${fmtBytes(q.size - q.sizeleft)} / ${fmtBytes(q.size)}
            ${q.timeleft ? " • ETA " + esc(q.timeleft) : ""}
          </div>
          ${q.diagnostic ? `<div class="artist-meta" style="color:#fde68a">${esc(q.diagnostic)}</div>` : ""}
        </div>
        <strong>${Math.round(q.progress)}%</strong>
      </div>
      <div class="progress-wrap"><div class="progress-bar" style="width:${q.progress}%"></div></div>
    </div>
  `).join("");
}

function renderHistory(hist) {
  const el = document.getElementById("tab-history");
  if (!hist.length) {
    el.innerHTML = `<div class="empty">No recent Lidarr history events.</div>`;
    return;
  }
  el.innerHTML = hist.map(h => {
    const evLow = (h.eventType || "").toLowerCase();
    const cls = evLow.includes("import") ? "b-ok" : (evLow.includes("fail") ? "b-err" : "b-dl");
    const when = h.date ? new Date(h.date).toLocaleString() : "";
    return `
      <div class="artist-row">
        <div>
          <div class="artist-name">${esc(h.artistName || "")}${h.artistName ? " — " : ""}${esc(h.albumTitle || h.sourceTitle)} <span class="badge ${cls}">${esc(h.eventType)}</span></div>
          <div class="artist-meta">${esc(when)}${h.quality ? " • " + esc(h.quality) : ""}</div>
        </div>
      </div>
    `;
  }).join("");
}

async function triggerArtistSearch(lidarrId, name) {
  try {
    await api(`/api/artist/${lidarrId}/search`, { method: "POST", body: "{}" });
    showToast(`Triggered Lidarr search for ${name}`);
    refreshMonitor();
  } catch (e) {
    showToast("Search error: " + e.message, 4500);
  }
}

async function untrackArtist(mbid) {
  try {
    await api(`/api/tracked/${encodeURIComponent(mbid)}`, { method: "DELETE" });
    refreshMonitor();
  } catch (e) {
    showToast("Error: " + e.message);
  }
}

async function openAlbums(lidarrId, name) {
  document.getElementById("modalTitle").textContent = `${name} — Lidarr Albums`;
  const body = document.getElementById("modalBody");
  body.innerHTML = `<div class="empty">Loading albums from Lidarr…</div>`;
  document.getElementById("modalOverlay").classList.add("open");
  try {
    const data = await api(`/api/artist/${lidarrId}/albums`);
    const albums = data.albums || [];
    if (!albums.length) {
      body.innerHTML = `<div class="empty">No albums loaded in Lidarr yet (metadata may still be refreshing).</div>`;
      return;
    }
    body.innerHTML = albums.map(alb => {
      const done = alb.trackCount > 0 && alb.percentOfTracks >= 99.5;
      const badge = done
        ? `<span class="badge b-ok">Imported (${alb.trackFileCount}/${alb.trackCount})</span>`
        : `<span class="badge ${alb.monitored ? "b-warn" : "b-muted"}">${alb.trackFileCount}/${alb.trackCount} tracks</span>`;
      return `
        <div class="artist-row">
          <div>
            <div class="artist-name">${esc(alb.title)} ${badge}</div>
            <div class="artist-meta">${esc(alb.albumType)} ${alb.releaseDate ? "• " + esc(alb.releaseDate) : ""}${alb.sizeOnDisk ? " • " + fmtBytes(alb.sizeOnDisk) : ""}</div>
          </div>
          <button class="sm primary" onclick="searchAlbum(${alb.id}, '${esc(alb.title)}')">Search Album</button>
        </div>
      `;
    }).join("");
  } catch (e) {
    body.innerHTML = `<div class="banner err">${esc(e.message)}</div>`;
  }
}

async function searchAlbum(albumId, title) {
  try {
    await api(`/api/album/${albumId}/search`, { method: "POST", body: "{}" });
    showToast(`Monitored & triggered search for "${title}"`);
    refreshMonitor();
  } catch (e) {
    showToast("Album search error: " + e.message, 4500);
  }
}

function closeModal() {
  document.getElementById("modalOverlay").classList.remove("open");
}

async function syncTagged() {
  try {
    const res = await api("/api/tracked/sync-tagged", { method: "POST", body: "{}" });
    showToast(res.message || "Synced from Lidarr");
    refreshMonitor();
  } catch (e) {
    showToast("Sync error: " + e.message, 4500);
  }
}

async function triggerEchoScan() {
  try {
    const res = await api("/api/echo/scan", { method: "POST", body: "{}" });
    showToast(res.ok ? "Triggered Echo Server library scan!" : (res.error || "Echo scan failed"));
  } catch (e) {
    showToast("Echo scan error: " + e.message, 4500);
  }
}

function togglePolling() {
  state.polling = !state.polling;
  document.getElementById("btnPausePoll").textContent = "Auto-refresh: " + (state.polling ? "ON" : "OFF");
  if (state.polling) refreshMonitor();
}

function startPoller() {
  clearInterval(state.pollTimer);
  state.pollTimer = setInterval(() => {
    if (state.polling && !document.hidden) refreshMonitor();
  }, 5000);
}

loadConfigAndTest();
startPoller();
</script>
</body>
</html>
"""


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Standalone Web UI to search Norwegian artists, add them to Lidarr, and monitor download progression."
    )
    parser.add_argument("--host", default="127.0.0.1", help="Bind host (default: 127.0.0.1; use 0.0.0.0 for LAN)")
    parser.add_argument("--port", type=int, default=8765, help="Port to listen on (default: 8765)")
    parser.add_argument(
        "--data-dir",
        default=os.environ.get("NORWEGIAN_LIDARR_DATA_DIR", str(Path.home() / ".config" / "norwegian-lidarr")),
        help="Directory for persisted settings and tracked artists",
    )
    parser.add_argument("--no-browser", action="store_true", help="Do not auto-open the web UI in a browser")
    return parser.parse_args(argv)


def main(argv: Optional[List[str]] = None) -> int:
    args = parse_args(argv)
    store = AppStore(Path(args.data_dir).expanduser())
    service = NorwegianLidarrService(store)
    handler_cls = build_handler(service)

    server = ThreadingHTTPServer((args.host, args.port), handler_cls)
    display_host = "127.0.0.1" if args.host in ("0.0.0.0", "") else args.host
    url = f"http://{display_host}:{args.port}"
    print(f"🇳🇴  {APP_NAME} v{APP_VERSION}")
    print(f"    Web UI:   {url}")
    print(f"    Data dir: {store.data_dir}")
    print("    Press Ctrl+C to stop.")

    if not args.no_browser:
        threading.Timer(0.6, lambda: webbrowser.open(url)).start()

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopping server…")
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
