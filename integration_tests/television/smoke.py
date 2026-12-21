"""Exercise a running disposable server on loopback. Writes data to four test accounts."""
import base64
import hashlib
import json
import os
import re
import time
import uuid
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import HTTPCookieProcessor, ProxyHandler, Request, build_opener


BASE = "http://127.0.0.1:" + str(int(os.environ.get("TV_PORT", "9000")))
api = build_opener(ProxyHandler({}))
browser = build_opener(ProxyHandler({}), HTTPCookieProcessor())


def request(client, path, headers, body=None, status=200):
    try:
        reply = client.open(Request(BASE + path, body, headers), timeout=20)
    except HTTPError as err:
        reply = err
    with reply:
        assert reply.code == status, f"{path} returned {reply.code}, expected {status}"
        if status == 200:
            assert reply.headers.get("Cache-Control") == "no-store"
        return reply.read().decode()


def post(operation, installation, token=None, data=None, status=200):
    headers = {"Content-Type": "application/json", "X-Installation-ID": installation}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    raw = request(api, "/v1/" + operation, headers, json.dumps(data or {}).encode(), status)
    return json.loads(raw)


def register(token=None, local=None):
    installation = str(uuid.uuid4())
    local = local or str(uuid.uuid4())
    result = post("auth/token", installation, token, {"localUserID": local})
    assert result["installationID"] == installation and len(result["accessToken"]) == 43
    return installation, local, result["userID"], result["accessToken"]


def verify_dashboard(device, key):
    request(browser, "/dashboard", {"Accept": "text/html"}, status=401)
    request(browser, "/dashboard/changes", {"Accept": "text/event-stream"}, status=401)
    credentials = ("admin:" + os.environ["TV_OPERATOR_PASSWORD"]).encode()
    headers = {"Authorization": "Basic " + base64.b64encode(credentials).decode(), "Accept": "text/html"}
    page = request(browser, "/dashboard", headers)
    assert "art2slop" in page and 'data-changes="/dashboard/changes"' in page
    token = re.search(r'name="csrfToken" value="([^"]+)"', page).group(1)
    headers["Content-Type"] = "application/x-www-form-urlencoded"

    request(browser, "/dashboard/query", headers, b"sql=SELECT", status=403)

    def run(sql, status=200):
        body = urlencode({"sql": sql, "csrfToken": token}).encode()
        return request(browser, "/dashboard/query", headers, body, status)

    assert "play_pause" in run("SELECT event_name FROM tv_daily_events WHERE event_name = 'play_pause' LIMIT 1")
    assert "<th scope=\"col\">shows</th>" in run("SELECT shows FROM tv_summary")
    assert "Query not run" in run("SELECT * FROM tv_private.profiles", status=400)

    def event_count():
        report = run("SELECT events FROM tv_summary")
        return int(re.search(r"<tbody>\s*<tr><td>(\d+)</td>", report).group(1))

    def expect_refresh(stream):
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            line = stream.readline()
            if line.startswith(b":") or line == b"\n":  # SSE heartbeat
                continue
            assert line == b"data: refresh\n" and stream.readline() == b"\n"
            return
        raise AssertionError("No dashboard update received")

    changes = Request(BASE + "/dashboard/changes", headers={
        "Authorization": headers["Authorization"], "Accept": "text/event-stream"
    })
    with browser.open(changes, timeout=20) as stream:
        assert stream.headers.get_content_type() == "text/event-stream"
        assert stream.headers.get("Cache-Control") == "no-store"
        expect_refresh(stream)  # Listener ready, including after reconnects.
        before = event_count()
        post("events", device, key, {"events": [
            {"id": 2, "occurredAt": time.time(), "event": "play_pause", "properties": "{}"}
        ]})
        expect_refresh(stream)
        assert event_count() == before + 1


def verify_playback_recommendations():
    shared = "Series-" + uuid.uuid4().hex
    partial, finished = shared + " A", shared + " Z"

    def viewer(history):
        device, local, _, key = register()
        post("profile", device, key, {"localUserID": local, "follows": []})
        session = str(uuid.uuid4())
        events = []
        for index, (name, completed) in enumerate(history):
            start = time.time() - 1200 + 360 * index
            episode = {"series_name": name, "season": 1, "episode": 1, "utc_offset": 0}
            actions = [("play_episode", 0, {"origin": "manual"}),
                       ("playback_time", 300, {"seconds": 300, "media_kind": "video"})]
            if completed:
                actions.append(("episode_finished", 301, {}))
            for event, elapsed, extra in actions:
                events.append({"id": len(events) + 1, "event": event, "occurredAt": start + elapsed,
                               "sessionID": session, "localUserID": local,
                               "properties": json.dumps(dict(episode, **extra))})
        post("events", device, key, {"events": events})
        return device, key

    target = viewer([(shared, True)])
    # Hold watch time equal. Recency and alphabetical order both favor the unfinished series.
    neighbor = viewer([(shared, True), (finished, True), (partial, False)])
    reply = post("recommendations", *target)
    assert set(reply) == {"recommendations"}
    rows = reply["recommendations"]
    assert all(set(row) == {"seriesName", "score"} for row in rows)
    assert [row["seriesName"] for row in rows] == [finished, partial]
    assert rows[0]["score"] > rows[1]["score"] > 0
    post("signout", *target)
    post("signout", *neighbor)


def main():
    if not os.environ.get("TV_OPERATOR_PASSWORD"):
        raise SystemExit("Set the disposable server's TV_OPERATOR_PASSWORD before running the smoke test.")
    with api.open(BASE + "/health", timeout=20) as health:
        assert json.load(health) == {"status": "ok"}
    request(api, "/pets/1", {}, status=404)
    first, profile, account, key = register()
    other, other_profile, other_account, other_key = register()
    assert account != other_account
    for route in ["profile", "events", "media", "transcript", "recommendations", "signout"]:
        post(route, first, status=401)
        post(route, other, key, status=401)
    post("auth/token", first, "invalid", {"localUserID": profile}, status=401)

    series = "TV-" + uuid.uuid4().hex
    unseen = series + " II"
    base = {"localUserID": profile, "follows": [series], "username": "owner_name"}
    saved = post("profile", first, key, base)
    assert not saved["conflict"]
    assert saved["profile"]["username"] == base["username"] and "email" not in saved["profile"]
    post("profile", other, other_key, {"localUserID": other_profile, "follows": [series, unseen]})
    suggestions = post("recommendations", first, key)["recommendations"]
    assert suggestions[0]["seriesName"] == unseen and suggestions[0]["score"] > 0

    batch = {"events": [{"id": 1, "occurredAt": time.time(), "event": "play_pause", "properties": "{}"}]}
    post("events", first, key, batch)
    post("events", first, key, batch)

    digest = hashlib.sha256(series.encode()).hexdigest()
    lookup = {"contentHash": digest}
    assert post("transcript", other, other_key, lookup)["transcript"] is None
    transcript = {"locale": "en-US", "engine": "speech_analyzer",
                  "segments": [{"startMs": 0, "endMs": 1000, "text": "Hello"}]}
    record = dict(lookup, title=series, transcript=transcript)
    post("media", first, key, record)
    post("media", other, other_key, record)
    assert post("transcript", other, other_key, lookup)["transcript"] == transcript

    restored, _, restored_id, restored_key = register(key, profile)
    assert account == restored_id and key != restored_key
    modified = dict(base, username="new_name")
    preview = post("profile", restored, restored_key, modified)
    assert preview["conflict"] and "email" not in preview["profile"]
    merged = post("profile", restored, restored_key,
                  dict(modified, resolution="merge", expectedRevision=preview["profile"]["revision"]))
    assert not merged["conflict"] and merged["profile"]["username"] == base["username"]
    assert "email" not in merged["profile"]

    post("signout", first, key)
    post("recommendations", first, key, status=401)
    post("auth/token", first, key, {"localUserID": profile}, status=401)
    post("recommendations", restored, restored_key)
    verify_dashboard(restored, restored_key)
    post("signout", restored, restored_key)
    post("signout", other, other_key)
    verify_playback_recommendations()
    print("Account, restore, profile conflict, analytics, transcript, dashboard and recommendation checks "
          "(follows, playback and completion) passed.")


if __name__ == "__main__":
    main()
