#!/usr/bin/env python3
"""Plan an official BSP Launcher release: which branches move and what the official configuration.json becomes.

Selection (both empty = release everything, the original officialbuild behaviour):
  - --images : image keys platform/osDistro/product/version, space separated; each releases its osDistro's branch
  - --scripts: platform:branch, space separated; official branch names (without _develop)

Official configuration.json = main's configuration.json, changed only where the release manager cannot choose:
  - a selected image is copied from develop to each of its develop locations (one per chipset), missing levels
    are created in develop's order, every level on the way takes develop's attributes (lock, azureToken, ...),
    and its locations that develop no longer has are removed
  - anything the menu lists stays as in main until selected: new images, changed content, new chipset locations
    and changed attributes of released images
  - a selected image fails when a level on its path turns lock or azureToken on or off while a released,
    unselected version shares that level: copying the switch would change that version too, and the menu lists
    that version as changed, so it can be selected with it
  - automatic, because the menu does not list it: a released image gone from develop is removed (reported),
    a LATEST version follows develop at every osDistro location that keeps a released or selected version
    (LATEST elsewhere is removed), and other level attributes (e.g. branch) follow develop on a selected path
  - levels left empty are dropped
  - release everything: develop's configuration.json byte for byte

Output:
  - --plan  : one line per CSV develop branch, "<platform>\\t<official branch>\\t<develop commit>\\t<release|keep>"
              (the config repo row is "release" when its configuration.json is to be updated)
  - --config: the official configuration.json, only when the config repo row is "release" (removed otherwise)

Every CSV row and selection is checked before failing, so all problems are reported at once;
a configuration.json that cannot be read stops earlier, since the selections are checked against it.
"""
import argparse
import copy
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
LATEST = "LATEST"
LEVELS = ("platform", "chipset", "product", "osDistro", "version")
# level switches the menu (gen_release_status.py) compares by truth value; other attributes it does not list
SWITCHES = ("lock", "azureToken")
# platform, branch, full commit hash; the rest of the line is free text.
# dailybuild.sh writes the CSV unquoted, so neither name may contain a comma.
ROW_RE = re.compile(r"([^,\s]+),([^,]+),([0-9a-f]{40}),")
PLATFORM_RE = re.compile(r"[A-Za-z0-9_]+")
# a branch name that is safe as a plan field and in a refspec; with valid_branch, stricter than git check-ref-format
BRANCH_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._/-]*")
# selection items are split on whitespace and image keys on "/", so no name may contain these
NAME_RE = re.compile(r"[^\s/:]+")
# names in configuration.json end up in the log, where the agent runs ##vso[ commands: plain characters only
LEVEL_NAME_RE = re.compile(r"[A-Za-z0-9._+()-]+")


class GitError(Exception):
    pass


def git(repo, *args):
    """stdout as bytes, so a file can be copied exactly"""
    r = subprocess.run(["git", "-C", str(repo), *args], capture_output=True)
    if r.returncode:
        raise GitError(f"git -C {repo} {' '.join(args)}: {r.stderr.decode(errors='replace').strip()}")
    return r.stdout


def valid_branch(name):
    """an official branch name; it may not end in _develop, which would make its tags look like develop tags"""
    return (BRANCH_RE.fullmatch(name) is not None and not name.startswith("refs/") and ".." not in name
            and not name.endswith(DEVELOP_SUFFIX)
            and all(part and not part.startswith(".") and not part.endswith((".", ".lock"))
                    for part in name.split("/")))


def reject_constant(name):
    raise ValueError(f"{name} is not valid JSON")


def write_atomic(path, data):
    tmp = Path(f"{path}.tmp")
    try:
        tmp.write_bytes(data)
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


# ========== Inputs ==========
def read_csv(csv_path, errors):
    """daily CSV -> {(platform, official branch): commit} of the _develop rows; problems go to errors"""
    lines = Path(csv_path).read_text().splitlines()
    header = next(i for i, line in enumerate(lines) if line.startswith("Platform,Branch,"))
    snapshot = {}
    # a record carries a commit message, so errors name the line instead of echoing it
    for number, line in enumerate(lines[header + 1:], header + 2):
        if not line:
            continue
        if not (m := ROW_RE.match(line)):
            errors.append(f"CSV line {number}: unparsable record (expected platform,branch,<40-hex commit>,...)")
            continue
        platform, branch, commit = m.groups()
        if not branch.endswith(DEVELOP_SUFFIX):
            continue
        key = (platform, branch.removesuffix(DEVELOP_SUFFIX))
        if not PLATFORM_RE.fullmatch(platform) or not valid_branch(key[1]):
            errors.append(f"CSV line {number}: unsupported platform or branch name")
        elif key in snapshot:
            errors.append(f"{platform} {branch}: listed more than once")
        else:
            snapshot[key] = commit
    return snapshot


def load_config(data):
    return json.loads(data, parse_constant=reject_constant)


def locations(cfg):
    """{(platform, chipset, product, osDistro, version): [root, platform, chipset, product, osDistro, version]}

    Levels are matched by name, so names must be unique among siblings; names are restricted to LEVEL_NAME_RE
    and an osDistro branch to a valid branch name, and errors name only the already checked parent levels.
    """
    found = {}

    def walk(chain, names):
        if len(names) == len(LEVELS):
            found[names] = chain
            return
        seen = set()
        for node in chain[-1][LEVELS[len(names)]]:
            name = node["name"]
            if not isinstance(name, str) or not LEVEL_NAME_RE.fullmatch(name):
                raise ValueError(f"{'/'.join(names) or 'top level'}: a {LEVELS[len(names)]} name has unsupported "
                                 f"characters")
            if name in seen:
                raise ValueError(f"{'/'.join(names + (name,))}: names must be unique among siblings")
            seen.add(name)
            walk(chain + [node], names + (name,))

    walk([cfg], ())
    return found


def image_key(location):
    platform, _, product, osdistro, version = location
    return platform, osdistro, product, version


def versions(cfg):
    """{(platform, osDistro, product, version): the osDistro's branch} of every version, LATEST included"""
    found = {}
    for location, chain in locations(cfg).items():
        branch = chain[4].get("branch")
        if branch is not None and not (isinstance(branch, str) and valid_branch(branch)):
            raise ValueError(f"{'/'.join(location)}: unsupported branch name")
        found[image_key(location)] = branch
    return found


# ========== Official configuration ==========
def find(cfg, names):
    node = cfg
    for depth, name in enumerate(names):
        node = next((n for n in node[LEVELS[depth]] if n["name"] == name), None)
        if node is None:
            return None
    return node


def place(siblings, node, order):
    """put node among siblings: replace its namesake, or insert after its nearest predecessor in order"""
    names = [n["name"] for n in siblings]
    if node["name"] in names:
        siblings[names.index(node["name"])] = node
        return
    ahead = set(order[:order.index(node["name"])])
    siblings.insert(max((i + 1 for i, n in enumerate(names) if n in ahead), default=0), node)


def copy_location(official, chain):
    """copy a develop version to its location in official; every level on the way takes develop's attributes"""
    node = official
    for depth in range(1, len(LEVELS) + 1):
        parent, source = chain[depth - 1], chain[depth]
        siblings = node[LEVELS[depth - 1]]
        if depth < len(LEVELS):
            child = LEVELS[depth]
            existing = next((n for n in siblings if n["name"] == source["name"]), None)
            # the new node takes over the existing children; the replaced node is not read again
            source = {k: ((existing or {}).get(child, []) if k == child else v) for k, v in source.items()}
        place(siblings, source, [n["name"] for n in parent[LEVELS[depth - 1]]])
        node = source


def remove_location(official, location):
    osdistro = find(official, location[:4])
    if osdistro is not None:
        osdistro["version"] = [v for v in osdistro["version"] if v["name"] != location[4]]


def prune(node, depth=0):
    """drop levels left without versions; the root always stays"""
    if depth == len(LEVELS):
        return True
    node[LEVELS[depth]] = [n for n in node[LEVELS[depth]] if prune(n, depth + 1)]
    return depth == 0 or bool(node[LEVELS[depth]])


def official_config(main, develop, selected, errors):
    """main updated with the selected images and the automatic changes (see the module docstring)"""
    official = copy.deepcopy(main) if main else {k: ([] if k == LEVELS[0] else v) for k, v in develop.items()}
    main_locations, develop_locations = locations(official), locations(develop)
    main_levels = {location[:d]: chain[d] for location, chain in main_locations.items() for d in range(len(LEVELS))}
    develop_keys = {image_key(location) for location in develop_locations}

    # automatic: a released image gone from develop
    for location in main_locations:
        if image_key(location) not in develop_keys:
            remove_location(official, location)

    # selected: develop's locations replace main's; record the levels whose switches change
    changed = {}
    for location, chain in develop_locations.items():
        if image_key(location) not in selected:
            continue
        for depth in range(len(LEVELS)):
            before = main_levels.get(location[:depth])
            flipped = [f for f in SWITCHES if before is not None and bool(before.get(f)) != bool(chain[depth].get(f))]
            if flipped:
                changed[location[:depth]] = flipped
        copy_location(official, chain)
    for location in main_locations:
        if image_key(location) in selected and location not in develop_locations:
            remove_location(official, location)
    if selected:
        official = {k: (official[k] if k == LEVELS[0] else v) for k, v in develop.items()}

    # automatic: LATEST follows develop wherever an osDistro keeps a released or selected version
    current = locations(official)
    keep_latest = {loc[:4] for loc in current if loc[4] != LATEST or image_key(loc) in selected}
    for location in current:
        if location[4] == LATEST:
            remove_location(official, location)
    for location, chain in develop_locations.items():
        if location[4] == LATEST and location[:4] in keep_latest:
            osdistro = find(official, location[:4])
            place(osdistro["version"], chain[5], [v["name"] for v in chain[4]["version"]])
    prune(official)

    unselected = [loc for loc in locations(official) if loc[4] != LATEST and image_key(loc) not in selected]
    for level, switches in changed.items():
        shared = sorted({"/".join(image_key(loc)) for loc in unselected if loc[:len(level)] == level})
        if shared:
            errors.append(f"{'/'.join(level) or 'top level'}: {' and '.join(switches)} switched in develop, which "
                          f"would also change released {', '.join(shared)}; select them too")
    return official


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--workdir", default=".", help="directory containing a clone of each platform repo (default: .)")
    ap.add_argument("--csv", required=True, help="daily build CSV")
    ap.add_argument("--images", default="", help="RELEASE_IMAGES")
    ap.add_argument("--scripts", default="", help="RELEASE_SCRIPTS")
    ap.add_argument("--plan", required=True, help="output release plan (TSV)")
    ap.add_argument("--config", required=True, help="output official configuration.json")
    args = ap.parse_args(argv)

    workdir, errors = Path(args.workdir), []
    try:
        snapshot = read_csv(args.csv, errors)
    except (OSError, UnicodeDecodeError) as e:
        sys.exit(f"[ERROR] {args.csv}: {e}")
    except StopIteration:
        sys.exit(f"[ERROR] {args.csv}: missing column header")
    config_key = (CONFIG_REPO, CONFIG_BRANCH.removesuffix(DEVELOP_SUFFIX))
    if config_key not in snapshot:
        errors.append(f"{CONFIG_REPO} {CONFIG_BRANCH}: not found in the CSV")
        sys.exit("\n".join(f"[ERROR] {e}" for e in errors))

    config_repo = workdir / CONFIG_REPO
    try:
        develop_raw = git(config_repo, "show", "--end-of-options", f"{snapshot[config_key]}:{CONFIG_FILE}")
        develop = load_config(develop_raw)
        branch_of = versions(develop)
        has_main = git(config_repo, "branch", "-r", "--list", "origin/main").strip()
        main_cfg = load_config(git(config_repo, "show", f"refs/remotes/origin/main:{CONFIG_FILE}")) if has_main else None
        removed = sorted(k for k in versions(main_cfg) if k not in branch_of and k[3] != LATEST) if main_cfg else []
    except (GitError, ValueError, KeyError, TypeError, AttributeError, RecursionError) as e:
        sys.exit(f"[ERROR] {CONFIG_REPO} {CONFIG_FILE}: {e!r}")

    images, scripts = args.images.split(), args.scripts.split()
    release_all = not images and not scripts
    branches, selected = set(), set()
    if release_all:
        print("[PLAN] RELEASE ALL: no images or scripts selected, every branch moves to the daily snapshot")
        branches = set(snapshot)
    for item in images:
        key = tuple(item.split("/"))
        if len(key) != 4 or not all(NAME_RE.fullmatch(n) for n in key):
            errors.append(f"image {item!r}: expected platform/osDistro/product/version")
        elif key not in branch_of:
            errors.append(f"image {item}: not in the develop snapshot's {CONFIG_FILE}")
        elif not branch_of[key]:
            errors.append(f"image {item}: its osDistro has no branch in {CONFIG_FILE}")
        # the platform name in configuration.json is the platform repo's name
        elif (key[0], branch_of[key]) not in snapshot:
            errors.append(f"image {item}: branch {key[0]}:{branch_of[key]} is not in the daily CSV")
        else:
            selected.add(key)
            branches.add((key[0], branch_of[key]))
    for item in scripts:
        platform, _, branch = item.partition(":")
        if not NAME_RE.fullmatch(platform) or not branch or platform == CONFIG_REPO:
            errors.append(f"script {item!r}: expected platform:branch of a platform repo")
        elif (platform, branch) not in snapshot:
            errors.append(f"script {item}: {branch}{DEVELOP_SUFFIX} is not in the daily CSV "
                          f"(give the official branch name, without {DEVELOP_SUFFIX})")
        else:
            branches.add((platform, branch))
    if release_all:
        config = develop_raw
    elif images:
        try:
            config = json.dumps(official_config(main_cfg, develop, selected, errors),
                                indent=4, ensure_ascii=False).encode("utf-8")
        except (ValueError, KeyError, TypeError, AttributeError, RecursionError) as e:
            errors.append(f"{CONFIG_REPO} {CONFIG_FILE}: {e!r}")
    else:
        config = None
    if errors:
        sys.exit("\n".join(f"[ERROR] {e}" for e in errors))

    if config is None:
        # a file left from an earlier run must not be taken for this release's config
        Path(args.config).unlink(missing_ok=True)
    else:
        branches.add(config_key)
        write_atomic(args.config, config)
        for key in removed:
            print(f"[WARN] {'/'.join(key)}: released but gone from develop, removed from official")
    lines = [f"{p}\t{b}\t{c}\t{'release' if (p, b) in branches else 'keep'}" for (p, b), c in snapshot.items()]
    write_atomic(args.plan, "".join(f"{line}\n" for line in lines).encode("utf-8"))
    for line in lines:
        print(f"[PLAN] {line.expandtabs(4)}")


if __name__ == "__main__":
    main()
