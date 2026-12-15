#!/bin/bash
set -e

CSV_FILE="aim_linux_bsp_launcher_v${DAILY_VERSION}_${DAILY_DATE}.csv"
CURR_PATH="${PWD}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUTPUT_DIR="${CURR_PATH}/${STORED}/${DAILY_DATE}"
CONFIG_REPO="AIM_Linux_BSP_Launcher"
PLAN_DIR="$(mktemp -d)"
PLAN_FILE="${PLAN_DIR}/plan.tsv"
OFFICIAL_CONFIG="${PLAN_DIR}/configuration.json"
trap 'rm -rf "$PLAN_DIR"' EXIT

# the clone directory of each platform is its name; REPO_NAMES keeps a fixed order for clone, dry-run and push
REPO_NAMES=(MTK NXP NVIDIA Qualcomm Rockchip AIM_Linux_BSP_Launcher)
declare -A REPOS=(
    [MTK]="https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/MTK"
    [NXP]="https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/NXP"
    [NVIDIA]="https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/NVIDIA"
    [Qualcomm]="https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/Qualcomm"
    [Rockchip]="https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/Rockchip"
    [AIM_Linux_BSP_Launcher]="https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/AIM_Linux_BSP_Launcher"
)

# Release variables are typed at release time. Accept only the characters each is specified to use, before
# anything prints or uses them: the agent runs ##vso[ logging commands found in the log, and some form paths.
INVALID=()
[[ "$DAILY_VERSION" =~ ^[0-9]+$ ]] || INVALID+=(DAILY_VERSION)
[[ "$DAILY_DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || INVALID+=(DAILY_DATE)
[[ "$OFFICIAL_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || INVALID+=(OFFICIAL_VERSION)
[[ "$STORED" =~ ^[A-Za-z0-9._/-]+$ && "$STORED" != *..* ]] || INVALID+=(STORED)
[[ "$RELEASE_IMAGES" =~ ^[A-Za-z0-9._/:+[:space:]-]*$ ]] || INVALID+=(RELEASE_IMAGES)
[[ "$RELEASE_SCRIPTS" =~ ^[A-Za-z0-9._/:+[:space:]-]*$ ]] || INVALID+=(RELEASE_SCRIPTS)
if [ ${#INVALID[@]} -gt 0 ]; then
    echo "[ERROR] unsupported characters or format in: ${INVALID[*]}"
    exit 1
fi

echo "[OFFICIAL] DailyBuildVersion = ${DAILY_VERSION}"
echo "[OFFICIAL] DailyDate = $DAILY_DATE"
echo "[OFFICIAL] OfficialVersion = $OFFICIAL_VERSION"
echo "[OFFICIAL] ReleaseImages = ${RELEASE_IMAGES}"
echo "[OFFICIAL] ReleaseScripts = ${RELEASE_SCRIPTS}"
echo "[OFFICIAL] Using CSV file: $CSV_FILE"

if [ ! -f "$CSV_FILE" ]; then
    echo "[ERROR] CSV file $CSV_FILE not found!"
    exit 1
fi

# ===========
# Functions
# ===========

CHECK_FAILED=()   # every check runs first, then all failures are reported together
declare -A PUSH_REFS  # repo -> refspecs to push, one per line
ADVANCED=0        # branches that move forward, including a new config main commit

# The version is global and only counts up: one more than the highest v<x.y.z>_main of the config repo
function check_version() {
    local LATEST_VERSION NEXT_VERSION
    LATEST_VERSION=$(git ls-remote --tags --refs "${REPOS[$CONFIG_REPO]}" \
        | sed -nE 's#^[0-9a-f]+\trefs/tags/v([0-9]+\.[0-9]+\.[0-9]+)_main$#\1#p' | sort -V | tail -n 1)
    if [ -z "$LATEST_VERSION" ]; then
        echo "[ERROR] no v<x.y.z>_main tag found in $CONFIG_REPO"
        exit 1
    fi
    NEXT_VERSION="${LATEST_VERSION%.*}.$(( 10#${LATEST_VERSION##*.} + 1 ))"
    if [ "$OFFICIAL_VERSION" != "$NEXT_VERSION" ]; then
        echo "[ERROR] OFFICIAL_VERSION must be $NEXT_VERSION (latest official release is $LATEST_VERSION)," \
             "got $OFFICIAL_VERSION. Refresh the release status and try again."
        exit 1
    fi
    echo "[OFFICIAL] Latest official release $LATEST_VERSION, releasing $OFFICIAL_VERSION"
    PREV_VERSION="$LATEST_VERSION"
    VERSION_CHECKED=1
}

# 不抓 tag：本地一定能建立 tag，遠端是否已存在交給 push --dry-run 判斷
function clone_repos() {
    local NAME
    for NAME in "${REPO_NAMES[@]}"; do
        rm -rf "$NAME"
        git clone --no-tags "${REPOS[$NAME]}" "$NAME"
    done
}

function plan_release() {
    python3 -I "${SCRIPT_DIR}/gen_official_config.py" \
        --workdir "$CURR_PATH" \
        --csv "$CSV_FILE" \
        --images="${RELEASE_IMAGES}" \
        --scripts="${RELEASE_SCRIPTS}" \
        --plan "$PLAN_FILE" \
        --config "$OFFICIAL_CONFIG"
}

# The plan comes from another program: accept only the exact shape it is specified to have,
# and no two rows of a repo may need the same tag (e.g. branches x and x_develop both make v<ver>_x_develop)
function check_plan() {
    local PLATFORM BRANCH COMMIT ACTION EXTRA TAG LINE=0
    local -A TAGS=()
    while IFS=$'\t' read -r PLATFORM BRANCH COMMIT ACTION EXTRA; do
        LINE=$((LINE + 1))
        if [ -n "$EXTRA" ] || [[ "$ACTION" != "release" && "$ACTION" != "keep" ]] \
            || ! [[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || [ -z "$PLATFORM" ] || [ -z "${REPOS[$PLATFORM]+x}" ] \
            || ! [[ "$BRANCH" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || [[ "$BRANCH" == *..* ]] \
            || ! git check-ref-format "refs/heads/$BRANCH"; then
            CHECK_FAILED+=("plan line $LINE is malformed")
            continue
        fi
        for TAG in "v${OFFICIAL_VERSION}_${BRANCH}" "v${OFFICIAL_VERSION}_${BRANCH}_develop"; do
            if [ -n "${TAGS[$PLATFORM/$TAG]+x}" ]; then
                CHECK_FAILED+=("$PLATFORM: tag $TAG would be needed by two branches")
            fi
            TAGS[$PLATFORM/$TAG]=1
        done
    done < "$PLAN_FILE"
}

function add_ref() {
    PUSH_REFS[$1]+="$2"$'\n'
}

# Official config: a commit on top of main whose files are the develop snapshot's, except configuration.json.
# The tree is built in a separate index, so no checkout is needed.
function config_commit() {
    local SNAPSHOT=$1 BASE=$2 BLOB TREE
    # runs in a command substitution, where set -e is off: every step checks its own result
    BLOB=$(git -C "$CONFIG_REPO" hash-object -w -- "$OFFICIAL_CONFIG") || return 1
    TREE=$(export GIT_INDEX_FILE="${PLAN_DIR}/index" \
        && git -C "$CONFIG_REPO" read-tree "$SNAPSHOT" \
        && git -C "$CONFIG_REPO" update-index --cacheinfo "100644,$BLOB,configuration.json" \
        && git -C "$CONFIG_REPO" write-tree) || return 1
    if [ -n "$BASE" ] && [ "$TREE" = "$(git -C "$CONFIG_REPO" rev-parse "$BASE^{tree}")" ]; then
        echo "$BASE"
    else
        git -C "$CONFIG_REPO" commit-tree "$TREE" ${BASE:+-p "$BASE"} -m "[BSP Launcher] Official release v${OFFICIAL_VERSION}"
    fi
}

# Every branch gets this version's tag: a released branch fast-forwards to the daily snapshot, the others keep
# their current official commit. git push itself (no force) enforces fast-forward and new tags, checked first
# with --dry-run on every repo; nothing is pushed unless all pass.
function build_refs() {
    local PLATFORM BRANCH COMMIT ACTION EXTRA OFFICIAL TARGET TAG
    while IFS=$'\t' read -r PLATFORM BRANCH COMMIT ACTION EXTRA; do
        TAG="v${OFFICIAL_VERSION}_${BRANCH}"
        if ! git -C "$PLATFORM" rev-parse -q --verify "$COMMIT^{commit}" > /dev/null; then
            CHECK_FAILED+=("$PLATFORM: snapshot commit $COMMIT of ${BRANCH}_develop not found")
            continue
        fi
        OFFICIAL=$(git -C "$PLATFORM" rev-parse -q --verify "refs/remotes/origin/$BRANCH^{commit}" || true)

        TARGET=""
        if [ "$ACTION" = "release" ] && [ "$PLATFORM" = "$CONFIG_REPO" ]; then
            if ! TARGET=$(config_commit "$COMMIT" "$OFFICIAL"); then
                CHECK_FAILED+=("$PLATFORM: could not build the official configuration commit")
                continue
            fi
        elif [ "$ACTION" = "release" ]; then
            TARGET="$COMMIT"
        elif [ -n "$OFFICIAL" ]; then
            TARGET="$OFFICIAL"
        fi
        if [ -n "$TARGET" ] && [ "$TARGET" != "$OFFICIAL" ]; then
            ADVANCED=$((ADVANCED + 1))
            add_ref "$PLATFORM" "$TARGET:refs/heads/$BRANCH"
        fi
        if [ -n "$TARGET" ]; then
            echo "[INFO] $PLATFORM $BRANCH: $ACTION -> ${TARGET:0:10}, tag $TAG"
            git -C "$PLATFORM" tag -a "$TAG" "$TARGET" -m "Official release $TAG"
            add_ref "$PLATFORM" "refs/tags/$TAG"
        else
            echo "[INFO] $PLATFORM $BRANCH: never released, develop tag only"
        fi
        git -C "$PLATFORM" tag -a "${TAG}_develop" "$COMMIT" -m "Develop snapshot for $TAG"
        add_ref "$PLATFORM" "refs/tags/${TAG}_develop"
    done < "$PLAN_FILE"

    if [ "$ADVANCED" -eq 0 ]; then
        CHECK_FAILED+=("nothing to release: no branch moves and the official configuration is unchanged")
    fi
}

# === dry-run：由 git 判斷 non-fast-forward / tag already exists ===
function dry_run_repos() {
    local NAME RESULT FLAG REF SUMMARY DST FAILED_BEFORE REFS
    for NAME in "${REPO_NAMES[@]}"; do
        [ -n "${PUSH_REFS[$NAME]}" ] || continue
        mapfile -t REFS < <(printf '%s' "${PUSH_REFS[$NAME]}")
        if RESULT=$(git -C "$NAME" push --dry-run --porcelain origin "${REFS[@]}" 2>&1); then
            continue
        fi
        FAILED_BEFORE=${#CHECK_FAILED[@]}
        while IFS=$'\t' read -r FLAG REF SUMMARY; do
            [ "$FLAG" = "!" ] || continue
            DST="${REF#*:}"
            CHECK_FAILED+=("$NAME: ${DST#refs/*/} $SUMMARY")
            # 診斷資訊：列出正式分支上不在快照裡的 commit
            if [[ "$DST" == refs/heads/* ]]; then
                echo "[CHECK][ERROR] $NAME ${DST#refs/heads/} $SUMMARY, commits not in snapshot:"
                git -C "$NAME" log --format='    %h %ad %an %s' --date=short \
                    "${REF%%:*}..refs/remotes/origin/${DST#refs/heads/}" -- || true
            fi
        done <<< "$RESULT"
        # 非 ref 層級的失敗（權限、網路等）
        if [ ${#CHECK_FAILED[@]} -eq "$FAILED_BEFORE" ]; then
            echo "$RESULT"
            CHECK_FAILED+=("$NAME: dry-run push failed (see log above)")
        fi
    done
}

function report_checks() {
    if [ ${#CHECK_FAILED[@]} -gt 0 ]; then
        echo "[ERROR] ${#CHECK_FAILED[@]} check(s) failed. Nothing pushed:"
        printf '  - %s\n' "${CHECK_FAILED[@]}"
        exit 1
    fi
}

# === 所有 repo 都通過 dry-run 才 push，避免中途失敗只推一半 ===
# Azure Repos 不支援 --atomic，每個 repo 以單一 push 送出所有 ref（已由 dry-run 驗證）
function push_repos() {
    local NAME REFS
    for NAME in "${REPO_NAMES[@]}"; do
        [ -n "${PUSH_REFS[$NAME]}" ] || continue
        mapfile -t REFS < <(printf '%s' "${PUSH_REFS[$NAME]}")
        echo "[PUSH] $NAME: ${REFS[*]}"
        git -C "$NAME" push origin "${REFS[@]}"
    done
    echo "[PUSH] All repos pushed."
    echo "=================================================="
}

# === 函數: 產生 release notes（與上一版 official 比較）到產出目錄 ===
function generate_release_notes() {
    python3 -I "${SCRIPT_DIR}/gen_release_notes.py" \
        --csv "$CSV_FILE" \
        --version "$OFFICIAL_VERSION" \
        --prev-version "$PREV_VERSION" \
        --daily-version "$DAILY_VERSION" \
        --daily-date "$DAILY_DATE" \
        --output "${OUTPUT_DIR}/aim_linux_bsp_launcher_v${OFFICIAL_VERSION}_${DAILY_DATE}_release_notes.txt"
}

# === 函數: prepend OfficialVersion 到 CSV ===
function prepend_official_version_to_csv() {
    local csv_file="$1"
    local official_version="$2"

    if [ ! -f "$csv_file" ]; then
        echo "[ERROR] CSV file $csv_file not found!"
        exit 1
    fi

    {
        echo "OfficialVersion"
        echo "$official_version"
        echo ""
        cat "$csv_file"
    } > "${csv_file}.tmp"

    mv "${csv_file}.tmp" "$csv_file"
    echo "[INFO] OfficialVersion $official_version prepended to $csv_file"
}

# === 函數：準備官方 package ===
function prepare_official_package() {
    local daily_version=$1
    local daily_date=$2
    local official_version=$3

    local base_name="aim_linux_bsp_launcher_v${daily_version}_${daily_date}"
    local official_base="aim_linux_bsp_launcher_v${official_version}_${daily_date}"

    echo "[INFO] Extracting ${base_name}.tgz..."
    tar -xzf "${base_name}.tgz"
    mv "${base_name}" "${official_base}"

    echo "[INFO] Creating ${official_base}.tgz..."
    tar -czf "${official_base}.tgz" "${official_base}"

    echo "[INFO] Generating md5 for ${official_base}.tgz..."
    md5sum "${official_base}.tgz" | awk '{print $1}' > "${official_base}.tgz.md5"

    echo "[INFO] Renaming CSV file..."
    mv "${base_name}.csv" "${official_base}.csv"

    echo "[INFO] Generating md5 for ${official_base}.csv..."
    md5sum "${official_base}.csv" | awk '{print $1}' > "${official_base}.csv.md5"

    echo "[DONE] Official package prepared: ${official_base}.tgz and ${official_base}.csv"
}

function copy_official_files() {
    local version=$1
    local date=$2
    local base_name="aim_linux_bsp_launcher_v${version}_${date}"

    # 拷貝所有相關檔案
    cp -v "${base_name}".* "${OUTPUT_DIR}/"

    echo "[INFO] All official files copied to ${OUTPUT_DIR}/"
}

# ===========
# Main
# ===========

# Make storage folder
if [ -e "$OUTPUT_DIR" ] ; then
	echo "[ADV] $OUTPUT_DIR had already been created"
else
	echo "[ADV] mkdir $OUTPUT_DIR"
	mkdir -p "$OUTPUT_DIR"
fi

check_version
# an expansion error (e.g. in arithmetic) leaves a function without tripping set -e: require the check to finish
if [ "$VERSION_CHECKED" != 1 ]; then
    echo "[ERROR] version check did not complete"
    exit 1
fi
clone_repos
plan_release
check_plan
report_checks
build_refs
dry_run_repos
report_checks
generate_release_notes
push_repos
prepend_official_version_to_csv "$CSV_FILE" "v${OFFICIAL_VERSION}"
prepare_official_package "$DAILY_VERSION" "$DAILY_DATE" "$OFFICIAL_VERSION"
copy_official_files "$OFFICIAL_VERSION" "$DAILY_DATE"

echo "[DONE] Official build v$OFFICIAL_VERSION complete!"
