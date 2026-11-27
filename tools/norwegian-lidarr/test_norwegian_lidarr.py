#!/usr/bin/env python3
"""Unit and HTTP integration tests for the standalone Norwegian Artists -> Lidarr web UI."""

from __future__ import annotations

import json
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))
import norwegian_lidarr as nl  # noqa: E402


class MockBackendState:
    def __init__(self) -> None:
        self.artists: List[Dict[str, Any]] = [
            {
                "id": 10,
                "artistName": "a-ha",
                "foreignArtistId": "7364dea6-ca9a-48e3-be01-b44ad0d19897",
                "monitored": True,
                "rootFolderPath": "/music",
                "path": "/music/a-ha",
                "tags": [1],
                "statistics": {
                    "albumCount": 11,
                    "trackFileCount": 110,
                    "trackCount": 110,
                    "percentOfTracks": 100.0,
                    "sizeOnDisk": 3_500_000_000,
                },
            }
        ]
        self.tags: List[Dict[str, Any]] = [{"id": 1, "label": "norwegian"}]
        self.queue: List[Dict[str, Any]] = []
        self.history: List[Dict[str, Any]] = []
        self.commands: List[Dict[str, Any]] = []
        self.posted_artists: List[Dict[str, Any]] = []
        self.posted_commands: List[Dict[str, Any]] = []
        self.echo_webhooks: List[Dict[str, Any]] = []
        self.echo_scans: List[Dict[str, Any]] = []
        self.next_artist_id = 20


def start_mock_servers(mock_state: MockBackendState):
    class LidarrHandler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: Any) -> None:
            return

        def _json(self, code: int, data: Any) -> None:
            raw = json.dumps(data).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self) -> None:
            if self.headers.get("X-Api-Key") != "secret-lidarr-key":
                self._json(401, {"message": "Unauthorized"})
                return
            parsed = urllib.parse.urlparse(self.path)
            qs = urllib.parse.parse_qs(parsed.query)
            if parsed.path == "/api/v1/system/status":
                self._json(200, {"appName": "Lidarr", "version": "2.8.2", "instanceName": "Home Lidarr"})
            elif parsed.path == "/api/v1/rootfolder":
                self._json(200, [{"id": 1, "path": "/music", "freeSpace": 500_000_000_000}])
            elif parsed.path == "/api/v1/qualityprofile":
                self._json(200, [{"id": 2, "name": "Lossless FLAC"}])
            elif parsed.path == "/api/v1/metadataprofile":
                self._json(200, [{"id": 3, "name": "Standard"}])
            elif parsed.path == "/api/v1/tag":
                self._json(200, mock_state.tags)
            elif parsed.path == "/api/v1/artist":
                self._json(200, mock_state.artists)
            elif parsed.path == "/api/v1/artist/lookup":
                term = (qs.get("term") or [""])[0]
                if "11111111-1111-1111-1111-111111111111" in term or "kaizers" in term.lower():
                    self._json(
                        200,
                        [
                            {
                                "artistName": "Kaizers Orchestra",
                                "foreignArtistId": "11111111-1111-1111-1111-111111111111",
                                "overview": "Norwegian alternative rock band from Bryne.",
                                "images": [],
                            }
                        ],
                    )
                else:
                    self._json(200, [])
            elif parsed.path == "/api/v1/album":
                aid = int((qs.get("artistId") or ["0"])[0])
                self._json(
                    200,
                    [
                        {
                            "id": 901,
                            "artistId": aid,
                            "title": "Ompa til du dør",
                            "albumType": "Album",
                            "releaseDate": "2001-09-01T00:00:00Z",
                            "monitored": True,
                            "statistics": {
                                "trackFileCount": 6,
                                "trackCount": 12,
                                "percentOfTracks": 50.0,
                                "sizeOnDisk": 180_000_000,
                            },
                        }
                    ],
                )
            elif parsed.path == "/api/v1/queue":
                self._json(200, {"records": mock_state.queue})
            elif parsed.path == "/api/v1/history":
                self._json(200, {"records": mock_state.history})
            elif parsed.path == "/api/v1/command":
                self._json(200, mock_state.commands)
            else:
                self._json(404, {"message": "Not found"})

        def do_POST(self) -> None:
            if self.headers.get("X-Api-Key") != "secret-lidarr-key":
                self._json(401, {"message": "Unauthorized"})
                return
            length = int(self.headers.get("Content-Length") or 0)
            body = json.loads(self.rfile.read(length).decode("utf-8")) if length else {}
            if self.path == "/api/v1/tag":
                tid = len(mock_state.tags) + 1
                tag = {"id": tid, "label": body.get("label", "")}
                mock_state.tags.append(tag)
                self._json(201, tag)
            elif self.path == "/api/v1/artist":
                mock_state.posted_artists.append(body)
                new_id = mock_state.next_artist_id
                mock_state.next_artist_id += 1
                created = {
                    **body,
                    "id": new_id,
                    "path": f"{body.get('rootFolderPath', '/music')}/{body.get('artistName', 'Artist')}",
                    "statistics": {
                        "albumCount": 1,
                        "trackFileCount": 0,
                        "trackCount": 12,
                        "percentOfTracks": 0.0,
                        "sizeOnDisk": 0,
                    },
                }
                mock_state.artists.append(created)
                self._json(201, created)
            elif self.path == "/api/v1/command":
                mock_state.posted_commands.append(body)
                self._json(201, {"id": 500, "name": body.get("name"), "status": "queued"})
            else:
                self._json(404, {"message": "Not found"})

        def do_PUT(self) -> None:
            length = int(self.headers.get("Content-Length") or 0)
            _ = self.rfile.read(length) if length else b""
            self._json(202, {"ok": True})

    class MBHandler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: Any) -> None:
            return

        def do_GET(self) -> None:
            raw = json.dumps(
                {
                    "count": 2,
                    "offset": 0,
                    "artists": [
                        {
                            "id": "11111111-1111-1111-1111-111111111111",
                            "name": "Kaizers Orchestra",
                            "sort-name": "Kaizers Orchestra",
                            "type": "Group",
                            "country": "NO",
                            "area": {"name": "Norway"},
                            "begin-area": {"name": "Bryne"},
                            "disambiguation": "Norwegian alternative rock band",
                            "life-span": {"begin": "2000", "ended": False},
                            "score": 100,
                            "tags": [{"count": 5, "name": "rock"}, {"count": 4, "name": "norwegian"}],
                        },
                        {
                            "id": "7364dea6-ca9a-48e3-be01-b44ad0d19897",
                            "name": "a-ha",
                            "sort-name": "a-ha",
                            "type": "Group",
                            "country": "NO",
                            "area": {"name": "Norway"},
                            "begin-area": {"name": "Oslo"},
                            "disambiguation": "Norwegian synth-pop band",
                            "life-span": {"begin": "1982", "ended": False},
                            "score": 98,
                            "tags": [{"count": 10, "name": "synth-pop"}],
                        },
                    ],
                }
            ).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

    class EchoHandler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: Any) -> None:
            return

        def do_POST(self) -> None:
            if self.headers.get("X-Echo-Token") != "654321":
                self.send_response(401)
                self.end_headers()
                return
            length = int(self.headers.get("Content-Length") or 0)
            body = json.loads(self.rfile.read(length).decode("utf-8")) if length else {}
            if self.path == "/api/v2/webhooks/lidarr":
                mock_state.echo_webhooks.append(body)
            elif self.path == "/api/v2/admin/scan":
                mock_state.echo_scans.append(body)
            raw = json.dumps({"ok": True}).encode("utf-8")
            self.send_response(202)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

    lidarr_srv = ThreadingHTTPServer(("127.0.0.1", 0), LidarrHandler)
    mb_srv = ThreadingHTTPServer(("127.0.0.1", 0), MBHandler)
    echo_srv = ThreadingHTTPServer(("127.0.0.1", 0), EchoHandler)
    for srv in (lidarr_srv, mb_srv, echo_srv):
        threading.Thread(target=srv.serve_forever, daemon=True).start()
    return lidarr_srv, mb_srv, echo_srv


class NorwegianLidarrTests(unittest.TestCase):
    def test_build_musicbrainz_query_handles_norwegian_and_filters(self) -> None:
        q = nl.build_musicbrainz_query(query="Åge Aleksandersen", genre="rock", artist_type="person")
        self.assertIn('(country:NO OR area:"Norway" OR beginarea:"Norway")', q)
        self.assertIn('artist:"Åge Aleksandersen"', q)
        self.assertIn('tag:"norwegian rock"', q)
        self.assertIn("type:person", q)

        q_relaxed = nl.build_musicbrainz_query(query="a-ha", strict_norway=False)
        self.assertNotIn("country:NO", q_relaxed)
        self.assertIn(r'artist:"a\-ha"', q_relaxed)

    def test_end_to_end_search_add_monitor_and_echo_nudge(self) -> None:
        mock_state = MockBackendState()
        lidarr_srv, mb_srv, echo_srv = start_mock_servers(mock_state)
        self.addCleanup(lidarr_srv.shutdown)
        self.addCleanup(lidarr_srv.server_close)
        self.addCleanup(mb_srv.shutdown)
        self.addCleanup(mb_srv.server_close)
        self.addCleanup(echo_srv.shutdown)
        self.addCleanup(echo_srv.server_close)

        with tempfile.TemporaryDirectory() as tmpdir:
            store = nl.AppStore(Path(tmpdir))
            store.update_config(
                {
                    "lidarrUrl": f"http://127.0.0.1:{lidarr_srv.server_port}",
                    "lidarrApiKey": "secret-lidarr-key",
                    "echoServerUrl": f"http://127.0.0.1:{echo_srv.server_port}",
                    "echoServerPin": "654321",
                    "autoNudgeEcho": True,
                }
            )
            mb_client = nl.MusicBrainzClient(
                base_url=f"http://127.0.0.1:{mb_srv.server_port}",
                min_interval=0.0,
            )
            service = nl.NorwegianLidarrService(store, mb_client=mb_client)
            app_srv = ThreadingHTTPServer(("127.0.0.1", 0), nl.build_handler(service))
            threading.Thread(target=app_srv.serve_forever, daemon=True).start()
            self.addCleanup(app_srv.shutdown)
            self.addCleanup(app_srv.server_close)
            base = f"http://127.0.0.1:{app_srv.server_port}"

            def get_json(path: str) -> Dict[str, Any]:
                with urllib.request.urlopen(base + path, timeout=5) as r:
                    return json.loads(r.read().decode("utf-8"))

            def post_json(path: str, payload: Dict[str, Any]) -> Dict[str, Any]:
                req = urllib.request.Request(
                    base + path,
                    data=json.dumps(payload).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=5) as r:
                    return json.loads(r.read().decode("utf-8"))

            # 1. Serve HTML UI
            with urllib.request.urlopen(base + "/", timeout=5) as r:
                body = r.read().decode("utf-8")
                self.assertEqual(r.status, HTTPStatus.OK)
                self.assertIn("Norwegian Artists", body)

            # 2. Test Lidarr connection auto-populates shared root folder & profiles
            test_res = get_json("/api/lidarr/test")
            self.assertTrue(test_res["ok"])
            self.assertEqual(test_res["config"]["rootFolderPath"], "/music")
            self.assertEqual(test_res["config"]["qualityProfileId"], 2)
            self.assertEqual(test_res["config"]["metadataProfileId"], 3)
            # Secrets are masked in public config
            self.assertNotIn("lidarrApiKey", test_res["config"])
            self.assertTrue(test_res["config"]["hasLidarrApiKey"])

            # 3. Search Norwegian artists & verify Lidarr cross-check
            search_res = get_json("/api/search?q=kaizers")
            self.assertEqual(len(search_res["artists"]), 2)
            by_name = {a["name"]: a for a in search_res["artists"]}
            self.assertFalse(by_name["Kaizers Orchestra"]["inLidarr"])
            self.assertTrue(by_name["a-ha"]["inLidarr"])
            self.assertEqual(by_name["a-ha"]["trackFileCount"], 110)

            # 4. Batch add search results (one new, one already in Lidarr)
            batch_res = post_json(
                "/api/add-batch",
                {
                    "artists": [
                        {"mbid": "11111111-1111-1111-1111-111111111111", "name": "Kaizers Orchestra"},
                        {"mbid": "7364dea6-ca9a-48e3-be01-b44ad0d19897", "name": "a-ha"},
                    ],
                    "monitorMode": "all",
                    "searchMissing": True,
                },
            )
            self.assertEqual(batch_res["added"], 1)
            self.assertEqual(batch_res["alreadyExisted"], 1)
            self.assertEqual(batch_res["errors"], 0)
            self.assertEqual(len(mock_state.posted_artists), 1)
            posted = mock_state.posted_artists[0]
            self.assertEqual(posted["rootFolderPath"], "/music")
            self.assertEqual(posted["qualityProfileId"], 2)
            self.assertEqual(posted["metadataProfileId"], 3)
            self.assertIn(1, posted["tags"])
            self.assertTrue(posted["addOptions"]["searchForMissingAlbums"])

            # 5. Simulate active download in Lidarr queue & verify progression monitor
            kaizers = next(a for a in mock_state.artists if a["artistName"] == "Kaizers Orchestra")
            mock_state.queue.append(
                {
                    "id": 77,
                    "artistId": kaizers["id"],
                    "albumId": 901,
                    "title": "Kaizers Orchestra - Ompa til du dør [FLAC]",
                    "artist": {"id": kaizers["id"], "artistName": "Kaizers Orchestra"},
                    "album": {"id": 901, "title": "Ompa til du dør"},
                    "status": "downloading",
                    "trackedDownloadState": "downloading",
                    "size": 400_000_000,
                    "sizeleft": 100_000_000,
                    "timeleft": "00:01:15",
                    "downloadClient": "SABnzbd",
                    "quality": {"quality": {"name": "FLAC"}},
                }
            )
            mon = get_json("/api/monitor")
            self.assertTrue(mon["connected"])
            self.assertEqual(mon["summary"]["trackedCount"], 2)
            self.assertEqual(mon["summary"]["activeDownloads"], 1)
            mon_by_name = {a["name"]: a for a in mon["artists"]}
            self.assertEqual(mon_by_name["Kaizers Orchestra"]["phase"], "downloading")
            self.assertEqual(mon_by_name["Kaizers Orchestra"]["liveProgress"], 75.0)
            self.assertEqual(mon_by_name["a-ha"]["phase"], "complete")

            # 6. Simulate import completion -> Echo webhook auto-nudge fires!
            mock_state.queue.clear()
            kaizers["statistics"]["trackFileCount"] = 12
            kaizers["statistics"]["percentOfTracks"] = 100.0
            mon2 = get_json("/api/monitor")
            mon2_by_name = {a["name"]: a for a in mon2["artists"]}
            self.assertEqual(mon2_by_name["Kaizers Orchestra"]["phase"], "complete")
            self.assertEqual(len(mock_state.echo_webhooks), 1)
            self.assertEqual(mock_state.echo_webhooks[0]["artist"]["name"], "Kaizers Orchestra")

            # 7. Album drill-down and manual Echo full scan
            albs = get_json(f"/api/artist/{kaizers['id']}/albums")
            self.assertEqual(len(albs["albums"]), 1)
            self.assertEqual(albs["albums"][0]["title"], "Ompa til du dør")

            scan_res = post_json("/api/echo/scan", {})
            self.assertTrue(scan_res["ok"])
            self.assertEqual(len(mock_state.echo_scans), 1)

    def test_parse_ai_artist_suggestions_handles_fences_and_dedupes(self) -> None:
        raw = """Here are your matches:
```json
{
  "artists": [
    {"name": "Kaizers Orchestra", "origin": "Bryne, Norway", "genre": "Rock", "audience": "Norwegian", "reason": "Iconic Norwegian alternative rock band"},
    {"name": "kaizers orchestra", "origin": "Norway", "genre": "Rock", "reason": "Duplicate"},
    {"name": "Vamp", "origin": "Haugesund, Norway", "genre": "Folk Rock", "audience": "Norwegian", "reason": "Classic Norwegian folk rock"}
  ]
}
```"""
        parsed = nl.parse_ai_artist_suggestions(raw)
        self.assertEqual(len(parsed), 2)
        self.assertEqual(parsed[0]["name"], "Kaizers Orchestra")
        self.assertEqual(parsed[0]["audience"], "Norwegian")
        self.assertEqual(parsed[1]["name"], "Vamp")

        # Truncated JSON recovery (e.g. MAX_TOKENS cutoff mid-array)
        truncated = (
            '{ "artists": [ '
            '{ "name": "Dagny", "origin": "Tromsø, Norway", "genre": "Pop", "audience": "Norwegian", "reason": "Pop hitmaker" }, '
            '{ "name": "Astrid S", "origin": "Berkåk, Norway", "genre": "Pop", "audience": "Norwegian", "reason": "Chart-topping singer" }, '
            '{ "name": "Gabrielle", "origin": "Bergen, Norway", "reason": "Cut off mid-senten'
        )
        recovered = nl.parse_ai_artist_suggestions(truncated)
        self.assertEqual([a["name"] for a in recovered], ["Dagny", "Astrid S"])

    def test_ai_discovery_and_auto_add_to_lidarr(self) -> None:
        import time

        mock_state = MockBackendState()
        lidarr_srv, mb_srv, echo_srv = start_mock_servers(mock_state)
        self.addCleanup(lidarr_srv.shutdown)
        self.addCleanup(lidarr_srv.server_close)
        self.addCleanup(mb_srv.shutdown)
        self.addCleanup(mb_srv.server_close)
        self.addCleanup(echo_srv.shutdown)
        self.addCleanup(echo_srv.server_close)

        # Mock OpenAI-compatible AI server returning a-ha (already in Lidarr) + Kaizers Orchestra (new)
        class MockAIHandler(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args: Any) -> None:
                return

            def do_POST(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                _ = self.rfile.read(length) if length else b""
                payload = {
                    "choices": [
                        {
                            "message": {
                                "content": json.dumps(
                                    {
                                        "artists": [
                                            {
                                                "name": "a-ha",
                                                "origin": "Oslo, Norway",
                                                "genre": "Synth-pop",
                                                "audience": "International",
                                                "reason": "Already in Lidarr - should be excluded",
                                            },
                                            {
                                                "name": "Kaizers Orchestra",
                                                "origin": "Bryne, Norway",
                                                "genre": "Rock",
                                                "audience": "Norwegian",
                                                "reason": "Classic Norwegian rock band matching criteria",
                                            },
                                        ]
                                    }
                                )
                            }
                        }
                    ]
                }
                raw = json.dumps(payload).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

        ai_srv = ThreadingHTTPServer(("127.0.0.1", 0), MockAIHandler)
        threading.Thread(target=ai_srv.serve_forever, daemon=True).start()
        self.addCleanup(ai_srv.shutdown)
        self.addCleanup(ai_srv.server_close)

        with tempfile.TemporaryDirectory() as tmpdir:
            store = nl.AppStore(Path(tmpdir))
            store.update_config(
                {
                    "lidarrUrl": f"http://127.0.0.1:{lidarr_srv.server_port}",
                    "lidarrApiKey": "secret-lidarr-key",
                    "aiProvider": "openai",
                    "aiModel": "mock-norwegian-curator",
                    "aiApiKey": "test-ai-key",
                    "aiBaseUrl": f"http://127.0.0.1:{ai_srv.server_port}",
                }
            )
            mb_client = nl.MusicBrainzClient(
                base_url=f"http://127.0.0.1:{mb_srv.server_port}",
                min_interval=0.0,
            )
            service = nl.NorwegianLidarrService(store, mb_client=mb_client)
            app_srv = ThreadingHTTPServer(("127.0.0.1", 0), nl.build_handler(service))
            threading.Thread(target=app_srv.serve_forever, daemon=True).start()
            self.addCleanup(app_srv.shutdown)
            self.addCleanup(app_srv.server_close)
            base = f"http://127.0.0.1:{app_srv.server_port}"

            def get_json(path: str) -> Dict[str, Any]:
                with urllib.request.urlopen(base + path, timeout=5) as r:
                    return json.loads(r.read().decode("utf-8"))

            def post_json(path: str, payload: Dict[str, Any]) -> Dict[str, Any]:
                req = urllib.request.Request(
                    base + path,
                    data=json.dumps(payload).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=5) as r:
                    return json.loads(r.read().decode("utf-8"))

            # 1. Test AI model endpoint
            t_res = post_json("/api/ai/test", {})
            self.assertTrue(t_res["ok"])
            self.assertEqual(t_res["model"], "mock-norwegian-curator")

            # 2. Start AI Discovery with autoAdd=True & excludeExisting=True
            job = post_json(
                "/api/ai/discover",
                {
                    "criteria": "Classic Norwegian rock bands",
                    "count": 10,
                    "audienceFocus": "norwegian",
                    "excludeExisting": True,
                    "autoAdd": True,
                    "searchMissing": True,
                },
            )
            self.assertIn("id", job)

            # 3. Poll until job completes
            final_job = job
            for _ in range(40):
                final_job = get_json(f"/api/ai/jobs/{job['id']}")
                if final_job["status"] != "running":
                    break
                time.sleep(0.05)

            self.assertEqual(final_job["status"], "done")
            self.assertEqual(final_job["addedCount"], 1)
            self.assertEqual(len(final_job["artists"]), 1)
            self.assertEqual(final_job["artists"][0]["name"], "Kaizers Orchestra")
            self.assertEqual(final_job["artists"][0]["addStatus"], "added")
            self.assertEqual(final_job["artists"][0]["aiAudience"], "Norwegian")
            # Verify Lidarr actually received POST /api/v1/artist with searchForMissingAlbums=True
            self.assertEqual(len(mock_state.posted_artists), 1)
            self.assertEqual(mock_state.posted_artists[0]["artistName"], "Kaizers Orchestra")
            self.assertTrue(mock_state.posted_artists[0]["addOptions"]["searchForMissingAlbums"])

    def test_wikipedia_and_spotify_sources_auto_add_to_lidarr(self) -> None:
        import time

        self.assertEqual(
            nl.normalize_wikipedia_category("https://no.wikipedia.org/wiki/Kategori:Norske_sangere"),
            "Kategori:Norske sangere",
        )
        self.assertEqual(nl.clean_wikipedia_artist_title("Aftenlandet (band)"), "Aftenlandet")
        self.assertIsNone(nl.clean_wikipedia_artist_title("Liste over norske rockeband"))
        self.assertEqual(
            nl.extract_spotify_playlist_id("https://open.spotify.com/playlist/6KvurbFc68DTA8gO4tOZsi?si=abc"),
            "6KvurbFc68DTA8gO4tOZsi",
        )

        mock_state = MockBackendState()
        lidarr_srv, mb_srv, echo_srv = start_mock_servers(mock_state)
        self.addCleanup(lidarr_srv.shutdown)
        self.addCleanup(lidarr_srv.server_close)
        self.addCleanup(mb_srv.shutdown)
        self.addCleanup(mb_srv.server_close)
        self.addCleanup(echo_srv.shutdown)
        self.addCleanup(echo_srv.server_close)

        class MockWikiHandler(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args: Any) -> None:
                return

            def do_GET(self) -> None:
                payload = {
                    "query": {
                        "categorymembers": [
                            {"ns": 0, "title": "Liste over norske grupper"},
                            {"ns": 0, "title": "a-ha"},
                            {"ns": 0, "title": "Kaizers Orchestra (band)"},
                        ]
                    }
                }
                raw = json.dumps(payload).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

        class MockSpotifyHandler(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args: Any) -> None:
                return

            def do_GET(self) -> None:
                next_data = {
                    "props": {
                        "pageProps": {
                            "state": {
                                "data": {
                                    "entity": {
                                        "name": "Top 50 norske rockeband",
                                        "trackList": [
                                            {"title": "Take On Me", "subtitle": "a-ha"},
                                            {"title": "Ompa til du dør", "subtitle": "Kaizers Orchestra"},
                                        ],
                                    }
                                }
                            }
                        }
                    }
                }
                body = f'<html><script id="__NEXT_DATA__" type="application/json">{json.dumps(next_data)}</script></html>'.encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        wiki_srv = ThreadingHTTPServer(("127.0.0.1", 0), MockWikiHandler)
        spot_srv = ThreadingHTTPServer(("127.0.0.1", 0), MockSpotifyHandler)
        threading.Thread(target=wiki_srv.serve_forever, daemon=True).start()
        threading.Thread(target=spot_srv.serve_forever, daemon=True).start()
        self.addCleanup(wiki_srv.shutdown)
        self.addCleanup(wiki_srv.server_close)
        self.addCleanup(spot_srv.shutdown)
        self.addCleanup(spot_srv.server_close)

        with tempfile.TemporaryDirectory() as tmpdir:
            store = nl.AppStore(Path(tmpdir))
            store.update_config(
                {
                    "lidarrUrl": f"http://127.0.0.1:{lidarr_srv.server_port}",
                    "lidarrApiKey": "secret-lidarr-key",
                }
            )
            service = nl.NorwegianLidarrService(
                store,
                mb_client=nl.MusicBrainzClient(base_url=f"http://127.0.0.1:{mb_srv.server_port}", min_interval=0.0),
                wiki_client=nl.NorwegianWikipediaClient(api_url=f"http://127.0.0.1:{wiki_srv.server_port}/w/api.php"),
                spotify_client=nl.SpotifyPlaylistArtistClient(embed_base_url=f"http://127.0.0.1:{spot_srv.server_port}/embed/playlist"),
            )
            app_srv = ThreadingHTTPServer(("127.0.0.1", 0), nl.build_handler(service))
            threading.Thread(target=app_srv.serve_forever, daemon=True).start()
            self.addCleanup(app_srv.shutdown)
            self.addCleanup(app_srv.server_close)
            base = f"http://127.0.0.1:{app_srv.server_port}"

            def get_json(path: str) -> Dict[str, Any]:
                with urllib.request.urlopen(base + path, timeout=5) as r:
                    return json.loads(r.read().decode("utf-8"))

            def post_json(path: str, payload: Dict[str, Any]) -> Dict[str, Any]:
                req = urllib.request.Request(
                    base + path,
                    data=json.dumps(payload).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=5) as r:
                    return json.loads(r.read().decode("utf-8"))

            # 1. Wikipedia source (review mode): skips a-ha (in Lidarr), finds Kaizers Orchestra
            wjob = post_json(
                "/api/sources/wikipedia",
                {
                    "categories": ["https://no.wikipedia.org/wiki/Kategori:Norske_musikkgrupper"],
                    "excludeExisting": True,
                    "autoAdd": False,
                },
            )
            for _ in range(40):
                wjob = get_json(f"/api/ai/jobs/{wjob['id']}")
                if wjob["status"] != "running":
                    break
                time.sleep(0.05)
            self.assertEqual(wjob["status"], "done")
            self.assertEqual([a["name"] for a in wjob["artists"]], ["Kaizers Orchestra"])

            # 2. Spotify playlist source (autoAdd=True): adds Kaizers Orchestra & starts Lidarr search!
            sjob = post_json(
                "/api/sources/spotify",
                {
                    "playlistUrl": "https://open.spotify.com/playlist/6KvurbFc68DTA8gO4tOZsi",
                    "excludeExisting": True,
                    "autoAdd": True,
                    "searchMissing": True,
                },
            )
            for _ in range(40):
                sjob = get_json(f"/api/ai/jobs/{sjob['id']}")
                if sjob["status"] != "running":
                    break
                time.sleep(0.05)
            self.assertEqual(sjob["status"], "done")
            self.assertEqual(sjob["addedCount"], 1)
            self.assertEqual(len(mock_state.posted_artists), 1)
            self.assertEqual(mock_state.posted_artists[0]["artistName"], "Kaizers Orchestra")

    def test_nrk_ranked_webpage_parser_fixes_typos(self) -> None:
        sample_html = """
        <html><head><title>Tidenes beste norske band</title></head>
        <body><article>
          <h2>Tidenes beste norske band:</h2>
          <p>1 Dum Dum Boys</p>
          <p>7 Aha</p>
          <p>10 Motorpsyhco</p>
          <p>13 Vamp</p>
          <p>32 Kaizers Orchestra</p>
          <h2>Vinnere av premiepakker:</h2>
          <p>1 Ola Nordmann</p>
        </article></body></html>
        """
        title, lines = nl.WebPageArtistClient.extract_clean_lines(sample_html)
        parsed = nl.WebPageArtistClient.parse_ranked_artists_from_lines(lines, page_title=title)
        names = [a["name"] for a in parsed]
        self.assertEqual(names, ["DumDum Boys", "a-ha", "Motorpsycho", "Vamp", "Kaizers Orchestra"])

    def test_snl_taxonomy_parser_flips_last_first_and_skips_nav(self) -> None:
        sample_snl = """
        <html><head><title>Norsk pop og rock – Store norske leksikon</title></head>
        <body>
          <a href="https://snl.no/users/sign_in">Logg inn</a>
          <a href="https://snl.no/.taxonomy/637">Musikk</a>
          <a href="https://snl.no/a-ha">a-ha</a>
          <a href="https://snl.no/Morten_Abel">Abel, Morten</a>
          <a href="https://snl.no/%C3%85ge_Aleksandersen">Aleksandersen, Åge</a>
          <a href="https://snl.no/Alex_-_sanger">Alex (sanger)</a>
          <a href="https://snl.no/Ane_Brun">Ane Brun</a>
        </body></html>
        """
        parsed = nl.WebPageArtistClient.parse_snl_taxonomy_html(sample_snl, page_title="Norsk pop og rock")
        names = [a["name"] for a in parsed]
        self.assertEqual(names, ["a-ha", "Morten Abel", "Åge Aleksandersen", "Alex", "Ane Brun"])

    def test_life_in_norway_bold_lead_parser(self) -> None:
        sample_html = """
        <html><body><article>
          <p><strong>A note to everyone in the comments</strong> — welcome!</p>
          <h2>Pop</h2>
          <p><strong>Astrid S.</strong> Pop singer from Berkåk.</p>
          <p><strong>Susanne Sundfør.</strong> Acclaimed vocalist.</p>
          <h2>Rock</h2>
          <p><strong>Raga Rockers.</strong> Legendary Oslo rock band.</p>
          <p><strong>Seigmen.</strong> Alternative rock icons.</p>
        </article></body></html>
        """
        parsed = nl.WebPageArtistClient.parse_bold_lead_artists_html(sample_html, page_title="Famous Norwegian Bands")
        self.assertEqual([a["name"] for a in parsed], ["Astrid S", "Susanne Sundfør", "Raga Rockers", "Seigmen"])
        self.assertEqual(parsed[0]["genre"], "Pop")
        self.assertEqual(parsed[2]["genre"], "Rock")


if __name__ == "__main__":
    unittest.main()
