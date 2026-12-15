#!/usr/bin/env python3
"""Generate the BSP Launcher release status: what a daily snapshot has that the official release does not.

  - develop state : the commits recorded in the daily build CSV
  - official state: the nearest official tag reachable from each official branch (see latest_official_tag)

Output (JSON):
  - images : every image version in develop or official, flagged released / inDevelop / changed
             key = (platform, osDistro, product, version); LATEST excluded
  - scripts: every develop branch in the CSV with its status against the official tag
             new / same / ahead / diverged; the config repo is always "config"

Every CSV row is validated and every branch is processed before failing, so all problems are reported at once.
"""
import argparse
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

CONFIG_REPO = "AIM_Linux_BSP_Launcher"
CONFIG_BRANCH = "main_develop"
CONFIG_FILE = "configuration.json"
DEVELOP_SUFFIX = "_develop"
COMMIT_LIMIT = 50
EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
# platform, branch (may contain commas), full commit hash; the rest of the line is free text
ROW_RE = re.compile(r"([^,]+),(.+?),([0-9a-f]{40}),")
DATE_RE = re.compile(r"_(\d{4}-\d{2}-\d{2})")
KERNEL_RE = re.compile(r"_kernel-([\d.]+)_")


class GitError(Exception):
    pass


def git(repo, *args):
    r = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True)
    if r.returncode:
        raise GitError(f"git -C {repo} {' '.join(args)}: {r.stderr.strip()}")
    return r.stdout


def git_ok(repo, *args):
    return subprocess.run(["git", "-C", str(repo), *args], capture_output=True).returncode == 0


def version_key(v):
    return tuple(int(x) for x in re.findall(r"\d+", v))


def natural_key(text):
    """'qli2.1.1' -> ('qli', 2, '.', 1, '.', 1, '') so numbers compare by value.

    re.split keeps text at even and numbers at odd positions, so two keys never compare int with str.
    """
    return tuple(int(t) if i % 2 else t for i, t in enumerate(re.split(r"(\d+)", text)))


def sha1(text):
    return hashlib.sha1(text.encode()).hexdigest()


# ========== Inputs ==========
def read_csv(csv_path):
    """daily CSV -> (daily version, daily date, [(platform, develop_branch, commit)])

    dailybuild.sh writes one record per line but escapes neither quotes nor commas,
    so each line is matched up to the commit hash instead of using a CSV parser.
    Every line after the column header must be a record; rows of non-develop branches are ignored.
    """
    lines = Path(csv_path).read_text().splitlines()
    # metadata header: a key line followed by its value line
    meta = {lines[i]: lines[i + 1] for i in range(len(lines) - 1) if lines[i] in ("DailyBuildVersion", "BuildDate")}
    header = next(i for i, line in enumerate(lines) if line.startswith("Platform,Branch,"))
    rows = [(m.groups() if (m := ROW_RE.match(line)) else (None, line, None)) for line in lines[header + 1:] if line]
    return (meta["DailyBuildVersion"].removeprefix("v"), meta["BuildDate"],
            [r for r in rows if r[0] is None or r[1].endswith(DEVELOP_SUFFIX)])


def validate(workdir, rows):
    """Errors of the snapshot rows; each must parse, keys must be unique, the commit must be on its develop branch."""
    errors, seen = [], set()
    for platform, branch, commit in rows:
        where = f"{platform} {branch}"
        if platform is None:
            errors.append(f"unparsable CSV record (expected platform,branch,<40-hex commit>,...): {branch!r}")
            continue
        if (platform, branch) in seen:
            errors.append(f"{where}: listed more than once")
        seen.add((platform, branch))
        if not (workdir / platform).is_dir():
            errors.append(f"{where}: no clone at {workdir / platform}")
        elif not git_ok(workdir / platform, "merge-base", "--is-ancestor", "--end-of-options",
                        commit, f"refs/remotes/origin/{branch}"):
            errors.append(f"{where}: commit {commit} is not on origin/{branch}")
    if (CONFIG_REPO, CONFIG_BRANCH) not in seen:
        errors.append(f"{CONFIG_REPO} {CONFIG_BRANCH}: not found in the CSV")
    return errors


def latest_official_tag(repo, branch, belongs):
    """Nearest tag reachable from origin/<branch> for which belongs(tag) holds; None if there is none.

    Defined by commit ancestry rather than by version number, so it follows whatever tag naming is used.
    Only when several such tags sit on that nearest commit does the version decide: the highest wins.
    """
    ref = f"refs/remotes/origin/{branch}"
    if not git_ok(repo, "rev-parse", "--verify", "--quiet", ref):
        return None
    tags = [t for t in git(repo, "tag", "--merged", ref, "--list", "v*").split()
            if not t.endswith(DEVELOP_SUFFIX) and belongs(t)]
    if not tags:
        return None
    # tag names cannot contain glob characters, so each one matches only itself
    nearest = git(repo, "describe", "--tags", "--abbrev=0", *(f"--match={t}" for t in tags), ref).strip()
    # A branch left out of a release gets that release's tag on the same commit, and describe does not
    # choose among tags on one commit by version; compare the version part (v<version>_<branch>), then the name
    same_commit = set(git(repo, "tag", "--points-at", f"refs/tags/{nearest}^{{commit}}").split()) & set(tags)
    return max(same_commit or {nearest}, key=lambda t: (version_key(t[1:].split("_", 1)[0]), t))


def load_config(repo, rev):
    return json.loads(git(repo, "show", "--end-of-options", f"{rev}:{CONFIG_FILE}"))


# ========== Images ==========
def image_rows(cfg):
    """{(platform, osDistro, product, version): row}; a product on several chipsets is merged into one row"""
    rows = {}
    for p in cfg["platform"]:
        for c in p["chipset"]:
            for pr in c["product"]:
                for o in pr["osDistro"]:
                    attrs = [[n.get("lock"), n.get("azureToken")] for n in (cfg, p, c, pr, o)]
                    for v in (v for v in o["version"] if v["name"] != "LATEST"):
                        levels = (cfg, p, c, pr, o, v)
                        row = rows.setdefault((p["name"], o["name"], pr["name"], v["name"]), {
                            "branch": o.get("branch"), "chipsets": set(), "kernels": set(), "dates": set(),
                            "locked": False, "token": False, "fragments": []})
                        row["chipsets"].add(c["name"])
                        row["locked"] |= any(bool(n.get("lock")) for n in levels)
                        row["token"] |= any(bool(n.get("azureToken")) for n in levels)
                        row["kernels"].update(m.group(1) for r in v["bsp"]["ramSize"]
                                              if (m := KERNEL_RE.search(r.get("manifestXML", ""))))
                        row["dates"].update(d for r in v["image"]["ramSize"] for s in r["storage"]
                                            for d in DATE_RE.findall(s.get("image", "")))
                        row["fragments"].append(json.dumps([c["name"], attrs, v], sort_keys=True))
    return rows


def fingerprint(row):
    return sha1("\n".join(sorted(row["fragments"])))


def images(develop, official):
    result = []
    for key in sorted(develop.keys() | official.keys(),
                      key=lambda k: (k[0].lower(), k[1], k[2], version_key(k[3]))):
        row = develop.get(key) or official[key]
        platform, os_distro, product, version = key
        result.append({
            "platform": platform,
            "osDistro": os_distro,
            "branch": row["branch"],
            "product": product,
            "version": version,
            "chipsets": sorted(row["chipsets"]),
            "kernel": ", ".join(sorted(row["kernels"], key=version_key)) or None,
            "date": max(row["dates"], default=None),
            "locked": row["locked"],
            "token": row["token"],
            "released": key in official,
            "inDevelop": key in develop,
            "changed": key in official and key in develop
                       and fingerprint(official[key]) != fingerprint(develop[key]),
        })
    return result


# ========== Scripts ==========
def commits(repo, *revs):
    """(newest COMMIT_LIMIT commits, total count) of a revision range"""
    out = git(repo, "log", f"-n{COMMIT_LIMIT}", "--date=short", "--format=%H%x1f%ad%x1f%an%x1f%s",
              "--end-of-options", *revs, "--")
    total = int(git(repo, "rev-list", "--count", "--end-of-options", *revs, "--"))
    return [dict(zip(("hash", "date", "author", "subject"), line.split("\x1f", 3)))
            for line in out.splitlines()], total


def script_entry(repo, platform, branch, develop_commit):
    if platform == CONFIG_REPO:
        belongs = lambda tag: True
    else:
        # Script repos hold several branches and forked branches share history, so a tag counts only for
        # its own branch: v<anything without "_">_<branch>, e.g. v1.0.12_<branch> or v1.0.13-Qualcomm_<branch>
        belongs = lambda tag: re.fullmatch(rf"v[^_]*_{re.escape(branch)}", tag) is not None
    tag = latest_official_tag(repo, branch, belongs)
    official_commit = git(repo, "rev-parse", "--verify", f"refs/tags/{tag}^{{commit}}").strip() if tag else None
    # Unreleased = not in the baseline: the branch's own official tag, or for a new branch every official tag
    # of the repo (a branch forked from a released one starts with nothing unreleased)
    baseline = [tag] if tag else [t for t in git(repo, "tag", "--list", "v*").split() if not t.endswith(DEVELOP_SUFFIX)]
    ahead, ahead_count = commits(repo, develop_commit, *(f"^refs/tags/{t}" for t in baseline))
    behind, behind_count = commits(repo, official_commit, f"^{develop_commit}") if tag else ([], 0)

    entry = {
        "platform": platform,
        "branch": branch,
        "status": "config" if platform == CONFIG_REPO
                  else "new" if not tag
                  else "same" if not ahead_count and not behind_count
                  else "ahead" if not behind_count
                  else "diverged",
        "developCommit": develop_commit,
        "officialTag": tag,
        "officialCommit": official_commit,
        "commitCount": ahead_count,
        "commits": ahead,
        "officialOnlyCount": behind_count,
        "officialOnly": behind,
    }
    if platform == CONFIG_REPO:
        # configuration.json comes from the image selection; any other file difference is worth showing
        changed = git(repo, "diff", "--name-only", "--end-of-options", official_commit or EMPTY_TREE, develop_commit)
        entry["otherFiles"] = sorted(f for f in changed.splitlines() if f != CONFIG_FILE)
    return entry


def write_atomic(path, text):
    tmp = Path(f"{path}.tmp")
    try:
        tmp.write_text(text, encoding="utf-8")
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--workdir", default=".", help="directory containing a clone of each platform repo (default: .)")
    ap.add_argument("--csv", required=True, help="daily build CSV")
    ap.add_argument("--output", required=True, help="output JSON file")
    args = ap.parse_args(argv)

    workdir = Path(args.workdir)
    try:
        daily_version, daily_date, rows = read_csv(args.csv)
    except (KeyError, StopIteration):
        sys.exit(f"[ERROR] {args.csv}: missing metadata or column header")
    errors = validate(workdir, rows)
    if errors:
        sys.exit("\n".join(f"[ERROR] {e}" for e in errors))

    # config repo last, platforms alphabetically, branches in natural order
    rows.sort(key=lambda r: (r[0] == CONFIG_REPO, r[0].lower(), natural_key(r[1].removesuffix(DEVELOP_SUFFIX))))
    scripts = []
    for platform, branch, commit in rows:
        try:
            scripts.append(script_entry(workdir / platform, platform, branch.removesuffix(DEVELOP_SUFFIX), commit))
        except GitError as e:
            errors.append(f"{platform} {branch}: {e}")

    config_repo = workdir / CONFIG_REPO
    develop_commit = next(c for p, b, c in rows if p == CONFIG_REPO and b == CONFIG_BRANCH)
    config_tag, develop, official = None, {}, {}
    try:
        config_tag = latest_official_tag(config_repo, CONFIG_BRANCH.removesuffix(DEVELOP_SUFFIX), lambda tag: True)
    except GitError as e:
        errors.append(f"{CONFIG_REPO}: {e}")
    for name, rev in (("develop", develop_commit), ("official", config_tag and f"refs/tags/{config_tag}")):
        if not rev:
            continue
        try:
            rows_of = image_rows(load_config(config_repo, rev))
        except (GitError, ValueError, KeyError, TypeError) as e:
            errors.append(f"{CONFIG_REPO} {CONFIG_FILE} at {name} {rev}: {e!r}")
            continue
        (develop if name == "develop" else official).update(rows_of)
    if errors:
        sys.exit("\n".join(f"[ERROR] {e}" for e in errors))

    status = {
        "generatedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "daily": {"version": daily_version, "date": daily_date},
        "official": {"tag": config_tag,
                     "version": (m.group(1) if config_tag and (m := re.match(r"v(\d+(?:\.\d+)*)", config_tag))
                                 else None)},
        "images": images(develop, official),
        "scripts": scripts,
    }
    write_atomic(args.output, json.dumps(status, indent=2, ensure_ascii=False) + "\n")

    imgs = status["images"]
    print(f"{args.output} written: official {config_tag or '-'}, "
          f"{sum(not i['released'] for i in imgs)} unreleased / {sum(i['changed'] for i in imgs)} changed / "
          f"{sum(not i['inDevelop'] for i in imgs)} official-only image versions, "
          f"{sum(s['status'] not in ('same', 'config') for s in scripts)} of {len(scripts)} script branches to release")
    return 0


if __name__ == "__main__":
    sys.exit(main())
