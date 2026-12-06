#!/usr/bin/env python3
"""
Generate isolated, deterministic stress fixtures for Perch benchmarks & verification:
  1. 200-PR list.json + 20 cached thumbnails (1600x1000 PNG) + 20 full pictures (2400x1500 PNG)
  2. 10,000-line diff + 50 comments + 20 images PRDetail JSON (details/bench_stress-1.json)
  3. 500 KB GFM Markdown PRDetail JSON (md_stress.json) for --mdtest throughput
  4. T3 SQLite database (statev2.sqlite) with 300 threads, 100 subagents, 100 runs
  5. 3 temporary git repos with 2 worktrees each + uncommitted diff for --scan / --writer / --check
  6. Offline mock `gh` CLI in <supportDir>/bin/gh with call counter
"""
import json
import os
import sqlite3
import struct
import subprocess
import sys
import zlib
from datetime import datetime, timezone, timedelta

def djb2_base36(s: str) -> str:
    h = 5381
    for b in s.encode("utf-8"):
        h = (((h << 5) & 0xFFFFFFFFFFFFFFFF) + h + b) & 0xFFFFFFFFFFFFFFFF
    digits = "0123456789abcdefghijklmnopqrstuvwxyz"
    if h == 0:
        return "0"
    out = []
    while h:
        out.append(digits[h % 36])
        h //= 36
    return "".join(reversed(out))

def write_png(path: str, width: int, height: int, seed: int = 0) -> None:
    """Fast pure-Python RGB PNG writer with non-trivial gradient stripes (valid, realistic size)."""
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    r_base = (seed * 53 + 40) % 200
    g_base = (seed * 97 + 60) % 200
    b_base = (seed * 131 + 80) % 200
    # Build 8 distinct scanline patterns and repeat for speed while remaining non-trivial
    patterns = []
    for band in range(8):
        row = bytearray([0])
        r = (r_base + band * 17) % 256
        g = (g_base + band * 23) % 256
        b = (b_base + band * 31) % 256
        # Horizontal gradient block every 32px
        block = bytes([r, g, b, (r + 40) % 256, (g + 30) % 256, (b + 20) % 256] * 16)
        rep = (width * 3) // len(block) + 1
        row.extend((block * rep)[: width * 3])
        patterns.append(bytes(row))
    raw = b"".join(patterns[(y * 8) // height] for y in range(height))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw, level=1)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)

def swift_reference_ts(dt: datetime) -> float:
    """Swift Codable Date default encoding = seconds since 2001-01-01T00:00:00Z."""
    ref = datetime(2001, 1, 1, tzinfo=timezone.utc)
    return (dt - ref).total_seconds()

def make_media(support_dir: str, count: int = 20):
    thumbs_dir = os.path.join(support_dir, "thumbs")
    pics_dir = os.path.join(support_dir, "pictures")
    os.makedirs(thumbs_dir, exist_ok=True)
    os.makedirs(pics_dir, exist_ok=True)
    urls = []
    for i in range(count):
        asset_id = f"bench-asset-{i:04d}-1111-2222-333344445555"
        url = f"https://github.com/user-attachments/assets/{asset_id}"
        urls.append(url)
        thumb_path = os.path.join(thumbs_dir, f"{asset_id}.png")
        if not os.path.exists(thumb_path):
            write_png(thumb_path, 900, 560, seed=i + 1)
        pic_path = os.path.join(pics_dir, f"{djb2_base36(url)}.png")
        if not os.path.exists(pic_path):
            write_png(pic_path, 2400, 1500, seed=i + 101)
    return urls

def make_10k_diff(file_count: int = 32, lines_per_file: int = 330) -> str:
    """Generate a realistic 10,500+ line multi-file Swift/TypeScript unified diff (all files < 400 lines so unfolded)."""
    out = []
    for f in range(file_count):
        ext = "swift" if f % 2 == 0 else "ts"
        path = f"Sources/Core/Module{f // 5}/Component{f}.{ext}"
        out.append(f"diff --git a/{path} b/{path}")
        out.append("index 1234567..89abcde 100644")
        out.append(f"--- a/{path}")
        out.append(f"+++ b/{path}")
        old_ln = 1
        new_ln = 1
        hunks = lines_per_file // 35
        for h in range(hunks):
            out.append(f"@@ -{old_ln},20 +{new_ln},25 @@ func handleBatch_{f}_{h}(items: [Record])")
            for k in range(5):
                out.append(f"  // Context line {h}.{k}: validate input buffer and check cache state")
                old_ln += 1; new_ln += 1
            for k in range(10):
                out.append(f"- let oldValue_{h}_{k} = legacyCompute(input: items[{k}], flag: false) // slow path")
                old_ln += 1
            for k in range(15):
                out.append(f"+ let fastValue_{h}_{k} = optimizedCompute(input: items[{k}], cache: &localCache, stride: {k + 1})")
                new_ln += 1
            for k in range(5):
                out.append(f"  return aggregate(result: state, count: {h * 10 + k})")
                old_ln += 1; new_ln += 1
            old_ln += 10; new_ln += 10
    return "\n".join(out) + "\n"

def make_markdown_blob(target_bytes: int = 512_000) -> str:
    chunk = (
        "## Performance Analysis & Verification\n\n"
        "This change optimizes `PRStore.refresh()` and eliminates **blocking subprocess forks** "
        "on the main thread. See https://github.com/bench/stress/pull/42 for context.\n\n"
        "- [x] Replace `gh api` calls with direct HTTP/2 `URLSession` requests\n"
        "- [x] Pre-decode thumbnails off the main thread using `CGImageSource`\n"
        "- [ ] Verify zero regressions on 10,000-line diffs\n\n"
        "> Note: Keep `Equatable` fast paths intact so scrolling stays locked at **120 fps**.\n\n"
        "| Metric | Before | After | Gain |\n"
        "| --- | --- | --- | --- |\n"
        "| Cold launch | 380 ms | 42 ms | 9.0x |\n"
        "| Diff scroll p95 | 24.5 ms | 3.1 ms | 7.9x |\n\n"
        "```swift\n"
        "func fastDecode(_ url: URL, maxPixels: Int) -> CGImage? {\n"
        "  guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }\n"
        "  return CGImageSourceCreateThumbnailAtIndex(src, 0, nil)\n"
        "}\n"
        "```\n\n"
    )
    repeats = max(1, target_bytes // len(chunk.encode("utf-8")))
    return chunk * repeats

def generate_pr_list(n_prs: int, media_urls: list, now: datetime):
    iso = now.strftime("%Y-%m-%dT%H:%M:%SZ")
    prs = []
    statuses = ["approved", "waiting", "blocked", "unreviewed"]
    for i in range(1, n_prs + 1):
        in_stack = i <= 60
        stack_idx = (i - 1) // 4 + 1 if in_stack else 0
        pos_in_stack = (i - 1) % 4
        head = f"feat/bench-pr-{i}"
        base = "main" if (not in_stack or pos_in_stack == 0) else f"feat/bench-pr-{i - 1}"
        imgs = [media_urls[i % len(media_urls)]] if i <= 20 else []
        if i == 1:
            imgs = media_urls[:] # PR #1 has all 20 images!
        status = statuses[i % len(statuses)]
        prs.append({
            "id": i,
            "title": f"Optimize subsystem #{i} rendering and caching pipeline",
            "url": f"https://github.com/bench/stress/pull/{i}",
            "head": head,
            "base": base,
            "updatedAt": iso,
            "headOid": f"deadbeef{i:032x}",
            "reviewDecision": "APPROVED" if status == "approved" else ("CHANGES_REQUESTED" if status == "blocked" else ""),
            "failedChecks": "unit-tests" if (i % 11 == 0) else "",
            "mergeState": "CLEAN",
            "runningChecks": "",
            "mergeMethod": "--squash",
            "fullTitle": f"perf(core): optimize subsystem #{i} rendering and caching pipeline",
            "isDraft": (i % 13 == 0),
            "status": status,
            "note": "Looks great, ready to land" if status == "approved" else "Please add a regression test for the edge case",
            "indent": 0,
            "hasParent": in_stack and pos_in_stack > 0,
            "hasChild": in_stack and pos_in_stack < 3,
            "group": stack_idx if in_stack else (100 + i // 10),
            "kind": "stack" if in_stack else "other",
            "groupName": f"Stack {stack_idx}" if in_stack else "On their own",
            "groupKey": f"s{stack_idx}" if in_stack else "other",
            "hue": stack_idx % 7 if in_stack else 7,
            "order": pos_in_stack + 1 if in_stack else 0,
            "short": f"Cuts latency on pipeline stage {i}",
            "lead": f"Benchmark fixture PR #{i}",
            "author": "benchuser",
            "avatar": "",
            "plus": 120 + (i * 17) % 900,
            "minus": 30 + (i * 11) % 300,
            "repo": "bench/stress",
            "imageURL": imgs[0] if imgs else None,
            "images": imgs,
            "videos": [],
            "conflicting": (i % 19 == 0),
            "baseOid": "cafebabe00000000000000000000000000000000",
            "rounds": [],
            "more": {
                "createdAt": swift_reference_ts(now - timedelta(hours=i)),
                "files": 4 + (i % 20),
                "comments": i % 15,
                "unresolved": i % 3,
                "labels": [{"name": "perf", "color": "22c55e"}],
                "reviewers": [{"login": "reviewer1", "avatar": "", "state": "APPROVED" if status == "approved" else "COMMENTED"}],
                "checksPassed": 8,
                "checksFailed": 1 if (i % 11 == 0) else 0,
                "checksRunning": 0
            }
        })
    return prs

def generate_detail_json(pr_id: int, media_urls: list, now: datetime, diff_text: str, extra_events: int = 50):
    iso = now.strftime("%Y-%m-%dT%H:%M:%SZ")
    stamp = iso + f"deadbeef{pr_id:032x}" + ""
    img_md = "\n".join(f"![Screenshot {idx + 1}]({u})" for idx, u in enumerate(media_urls))
    body = (
        "# Hyper-Perch Stress Pull Request\n\n"
        "This PR exercises a **10,000-line multi-file diff**, 50 conversation events, and 20 embedded high-resolution screenshots.\n\n"
        + img_md
        + "\n\n"
        + make_markdown_blob(4000)
    )
    events = []
    for k in range(extra_events):
        t = now - timedelta(minutes=extra_events - k)
        threads = []
        if k % 5 == 0:
            threads.append({
                "id": f"thread-{k}",
                "path": f"Sources/Core/Module0/Component{k % 5}.swift",
                "line": 12 + (k % 20),
                "resolved": (k % 10 == 0),
                "outdated": False,
                "hunk": "@@ -10,5 +10,7 @@\n- let old = 1\n+ let fast = 2",
                "notes": [{
                    "id": f"note-{k}",
                    "author": "reviewer1",
                    "body": f"Thread comment #{k}: check `fastValue` allocation here.",
                    "at": swift_reference_ts(t)
                }],
                "side": "RIGHT"
            })
        events.append({
            "id": f"ev-{k}",
            "review": (k % 3 == 0),
            "author": "reviewer1" if k % 2 == 0 else "benchuser",
            "state": "COMMENTED",
            "body": f"### Round {k + 1}\n\nReviewed batch {k}: looks solid, verified benchmarks and **120 fps** scrolling.\n\n- Checked `CodeView` draw cost\n- Checked `PRStore` diffing",
            "at": swift_reference_ts(t),
            "key": t.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "threads": threads
        })
    commits = [{
        "id": f"{k:040x}",
        "message": f"perf: step {k} optimize hot path",
        "author": "benchuser",
        "at": swift_reference_ts(now - timedelta(minutes=k * 5)),
        "state": "SUCCESS"
    } for k in range(1, 16)]
    checks = [{
        "id": str(k),
        "name": f"CI / Job {k}",
        "state": "SUCCESS",
        "url": f"https://github.com/bench/stress/actions/runs/{1000 + k}",
        "seconds": 35 + k * 4
    } for k in range(12)]
    return {
        "number": pr_id,
        "nodeId": f"PR_kwDOBench{pr_id}",
        "title": f"Optimize subsystem #{pr_id} rendering and caching pipeline",
        "url": f"https://github.com/bench/stress/pull/{pr_id}",
        "state": "OPEN",
        "isDraft": False,
        "body": body,
        "author": "benchuser",
        "createdAt": swift_reference_ts(now - timedelta(days=1)),
        "stamp": stamp,
        "additions": 6500,
        "deletions": 3500,
        "changedFiles": 25,
        "head": f"feat/bench-pr-{pr_id}",
        "base": "main",
        "commitCount": 15,
        "commits": commits,
        "checks": checks,
        "events": events,
        "diff": diff_text,
        "diffNote": None,
        "fetched": swift_reference_ts(now + timedelta(hours=1)),
        "headOid": f"deadbeef{pr_id:032x}",
        "viewed": {},
        "reviewers": [{"login": "reviewer1", "avatar": "", "state": "APPROVED"}]
    }

def generate_mock_gh(support_dir: str, prs: list, now: datetime):
    bin_dir = os.path.join(support_dir, "bin")
    os.makedirs(bin_dir, exist_ok=True)
    iso = now.strftime("%Y-%m-%dT%H:%M:%SZ")
    # Build GraphQL response payload for PRStore.refresh()
    repo_map = {}
    for p in prs:
        n = p["id"]
        body_md = "\n".join(f"![Screenshot]({u})" for u in p["images"])
        repo_map[f"p{n}"] = {
            "number": n,
            "state": "OPEN",
            "title": p["fullTitle"],
            "url": p["url"],
            "updatedAt": p["updatedAt"],
            "headRefName": p["head"],
            "baseRefName": p["base"],
            "headRefOid": p["headOid"],
            "baseRefOid": p["baseOid"],
            "reviewDecision": p["reviewDecision"],
            "isDraft": p["isDraft"],
            "mergeable": "CONFLICTING" if p["conflicting"] else "MERGEABLE",
            "mergeStateStatus": p["mergeState"],
            "body": body_md,
            "additions": p["plus"],
            "deletions": p["minus"],
            "createdAt": iso,
            "changedFiles": p["more"]["files"],
            "author": {"login": "benchuser", "avatarUrl": ""},
            "labels": {"nodes": p["more"]["labels"]},
            "allComments": {"totalCount": p["more"]["comments"]},
            "reviewThreads": {"nodes": []},
            "latestReviews": {"nodes": []},
            "reviewRequests": {"nodes": []},
            "repository": {
                "nameWithOwner": "bench/stress",
                "squashMergeAllowed": True,
                "mergeCommitAllowed": True,
                "rebaseMergeAllowed": True
            },
            "commits": {"nodes": [{"commit": {"committedDate": iso, "authoredDate": iso, "parents": {"totalCount": 1}}}]},
            "last": {"nodes": [{"commit": {"statusCheckRollup": {"contexts": {"nodes": []}}}}]},
            "reviews": {"nodes": []},
            "comments": {"nodes": []},
            "timelineItems": {"nodes": []}
        }
    gql_path = os.path.join(support_dir, "mock_gql.json")
    with open(gql_path, "w") as f:
        json.dump({"data": {"r0": repo_map}}, f)
    nums_path = os.path.join(support_dir, "mock_nums.txt")
    with open(nums_path, "w") as f:
        f.write("\n".join(str(p["id"]) for p in prs) + "\n")

    gh_path = os.path.join(bin_dir, "gh")
    script = f"""#!/usr/bin/env bash
COUNT_FILE="${{PERCH_GH_COUNT_FILE:-}}"
if [[ -n "$COUNT_FILE" ]]; then echo 1 >> "$COUNT_FILE"; fi
case "$*" in
  *"auth token"*) echo "gho_mock_bench_token_0000000000000000000" ;;
  *"stack --version"*) exit 1 ;;
  *"/pulls?state=open"*) cat "{nums_path}" ;;
  *"/stacks?"*) echo "[]" ;;
  *"api graphql"*) cat "{gql_path}" ;;
  *) echo "{{}}" ;;
esac
"""
    with open(gh_path, "w") as f:
        f.write(script)
    os.chmod(gh_path, 0o755)

def generate_t3_sqlite(t3_home: str):
    userdata = os.path.join(t3_home, "userdata")
    os.makedirs(userdata, exist_ok=True)
    db_path = os.path.join(userdata, "statev2.sqlite")
    if os.path.exists(db_path):
        os.remove(db_path)
    conn = sqlite3.connect(db_path)
    cur = conn.cursor()
    cur.executescript("""
    CREATE TABLE orchestration_v2_projection_threads (
      thread_id TEXT PRIMARY KEY,
      title TEXT,
      updated_at TEXT,
      archived_at TEXT,
      deleted_at TEXT,
      payload_json TEXT
    );
    CREATE TABLE orchestration_v2_projection_runs (
      run_id TEXT PRIMARY KEY,
      thread_id TEXT,
      status TEXT
    );
    CREATE TABLE orchestration_v2_projection_subagents (
      subagent_id TEXT PRIMARY KEY,
      thread_id TEXT,
      child_thread_id TEXT,
      status TEXT,
      started_at TEXT,
      completed_at TEXT,
      updated_at TEXT,
      payload_json TEXT
    );
    """)
    now = datetime.now(timezone.utc)
    for i in range(1, 301):
        tid = f"thread-{i:04d}"
        ts = (now - timedelta(minutes=i)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
        prs = [{"repository": "bench/stress", "number": i}] if i <= 50 else []
        payload = json.dumps({
            "projectId": "proj-1",
            "branch": f"feat/bench-pr-{i}",
            "pullRequests": prs,
            "modelSelection": {"instanceId": "inst-1", "model": "claude-sonnet", "options": []},
            "lineage": {}
        })
        cur.execute(
            "INSERT INTO orchestration_v2_projection_threads VALUES (?, ?, ?, ?, NULL, ?)",
            (tid, f"Chat thread #{i}: optimize subsystem", ts, ts if i % 7 == 0 else None, payload)
        )
        cur.execute(
            "INSERT INTO orchestration_v2_projection_runs VALUES (?, ?, ?)",
            (f"run-{i:04d}", tid, "running" if i <= 5 else "completed")
        )
    for j in range(1, 101):
        parent_tid = f"thread-{(j % 30) + 1:04d}"
        child_tid = f"child-{j:04d}"
        ts = (now - timedelta(minutes=j)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
        child_payload = json.dumps({
            "pullRequests": [{"repository": "bench/stress", "number": j}],
            "lineage": {"parentThreadId": parent_tid}
        })
        cur.execute(
            "INSERT INTO orchestration_v2_projection_threads VALUES (?, ?, ?, NULL, NULL, ?)",
            (child_tid, f"Subagent child #{j}", ts, child_payload)
        )
        sub_payload = json.dumps({
            "title": f"Optimize module {j}",
            "model": "claude-sonnet-4",
            "prompt": f"Investigate and optimize module {j} performance.\n\n" + ("Detail line.\n" * 10),
            "result": f"Completed optimization in https://github.com/bench/stress/pull/{j}\n\n" + ("Result line.\n" * 10)
        })
        cur.execute(
            "INSERT INTO orchestration_v2_projection_subagents VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            (f"sub-{j:04d}", parent_tid, child_tid, "working" if j <= 4 else "completed", ts, None if j <= 4 else ts, ts, sub_payload)
        )
    conn.commit()
    conn.close()

def generate_git_repos(repos_root: str):
    os.makedirs(repos_root, exist_ok=True)
    paths = []
    env = os.environ.copy()
    env.update({
        "GIT_AUTHOR_NAME": "Bench", "GIT_AUTHOR_EMAIL": "bench@example.com",
        "GIT_COMMITTER_NAME": "Bench", "GIT_COMMITTER_EMAIL": "bench@example.com"
    })
    for idx in range(1, 4):
        repo = os.path.join(repos_root, f"repo-{idx}")
        if not os.path.exists(os.path.join(repo, ".git")):
            os.makedirs(repo, exist_ok=True)
            subprocess.run(["git", "-C", repo, "init", "-q", "-b", "main"], check=True, env=env)
            subprocess.run(["git", "-C", repo, "remote", "add", "origin", f"https://github.com/bench/repo-{idx}.git"], check=True, env=env)
            with open(os.path.join(repo, "app.swift"), "w") as f:
                f.write("func main() { print(\"hello\") }\n" * 20)
            subprocess.run(["git", "-C", repo, "add", "."], check=True, env=env)
            subprocess.run(["git", "-C", repo, "commit", "-q", "-m", "init"], check=True, env=env)
            for wt in range(1, 3):
                wt_dir = os.path.join(repos_root, f"repo-{idx}-wt{wt}")
                subprocess.run(["git", "-C", repo, "worktree", "add", "-q", "-b", f"feat/wt-{idx}-{wt}", wt_dir], check=True, env=env)
            if idx == 1:
                # Add a feature branch with diff + uncommitted change for --check / --writer
                subprocess.run(["git", "-C", repo, "checkout", "-q", "-b", "feat/bench-pr-1"], check=True, env=env)
                with open(os.path.join(repo, "app.swift"), "a") as f:
                    f.write("func fastPath() -> Int { return 42 }\n")
                subprocess.run(["git", "-C", repo, "commit", "-q", "-am", "add fastPath"], check=True, env=env)
                with open(os.path.join(repo, "app.swift"), "a") as f:
                    f.write("// uncommitted tweak\n")
        paths.append(repo)
    return paths

def main():
    if len(sys.argv) < 3:
        print("usage: gen_fixtures.py <base_dir> <mode:stress200|stress_detail|common>", file=sys.stderr)
        sys.exit(2)
    base_dir = sys.argv[1]
    mode = sys.argv[2]
    support_dir = os.path.join(base_dir, "Library", "Application Support", "Perch")
    os.makedirs(support_dir, exist_ok=True)
    now = datetime.now(timezone.utc)

    if mode == "common":
        # Shared fixtures: T3 sqlite, git repos, 500 KB Markdown fixture
        generate_t3_sqlite(os.path.join(base_dir, "t3"))
        repos = generate_git_repos(os.path.join(base_dir, "repos"))
        md_detail = generate_detail_json(999, [], now, "", extra_events=1)
        md_detail["events"][0]["author"] = "mdbench"
        md_detail["events"][0]["body"] = make_markdown_blob(512_000)
        with open(os.path.join(base_dir, "md_stress.json"), "w") as f:
            json.dump(md_detail, f)
        print(json.dumps({"repos": repos}))
    elif mode == "stress200":
        media_urls = make_media(support_dir, count=20)
        prs = generate_pr_list(200, media_urls, now)
        with open(os.path.join(support_dir, "list.json"), "w") as f:
            json.dump({"repo": "bench/stress", "author": "benchuser", "prs": prs}, f)
        generate_mock_gh(support_dir, prs, now)
    elif mode == "stress_detail":
        media_urls = make_media(support_dir, count=20)
        prs = generate_pr_list(1, media_urls, now)
        with open(os.path.join(support_dir, "list.json"), "w") as f:
            json.dump({"repo": "bench/stress", "author": "benchuser", "prs": prs}, f)
        details_dir = os.path.join(support_dir, "details")
        os.makedirs(details_dir, exist_ok=True)
        diff_text = make_10k_diff(file_count=32, lines_per_file=330)
        detail = generate_detail_json(1, media_urls, now, diff_text, extra_events=50)
        with open(os.path.join(details_dir, "bench_stress-1.json"), "w") as f:
            json.dump(detail, f)
        generate_mock_gh(support_dir, prs, now)

if __name__ == "__main__":
    main()
