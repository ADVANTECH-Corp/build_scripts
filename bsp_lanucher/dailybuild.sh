#!/bin/bash

echo "[ADV] DATE = ${DATE}"
echo "[ADV] STORED = ${STORED}"
echo "[ADV] RELEASE_VERSION = ${RELEASE_VERSION}"

CURR_PATH="${PWD}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELEASE_FOLDER="aim_linux_bsp_launcher_v${RELEASE_VERSION}_${DATE}"
OUTPUT_DIR="${CURR_PATH}/${STORED}/${DATE}"

# 多個 Azure DevOps Repo URL
REPOS=(
    "https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/MTK"
    "https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/NXP"
    "https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/NVIDIA"
    "https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/Qualcomm"
    "https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/Rockchip"
    "https://AIM-Linux@dev.azure.com/AIM-Linux/AIM_Linux_BSP_Launcher/_git/AIM_Linux_BSP_Launcher"
)

# ===========
#  Functions
# ===========
function get_source_code_and_gen_csv_file()
{
    echo "[ADV] get bsp launcher source code"
    mkdir $RELEASE_FOLDER
    pushd $RELEASE_FOLDER 2>&1 > /dev/null
	
    CSV_FILE="../$RELEASE_FOLDER.csv"

    # 寫 metadata header
    {
        echo "DailyBuildVersion"
        echo "v${RELEASE_VERSION}"
        echo ""
        echo "BuildDate"
        echo "${DATE}"
        echo ""
        echo "Platform,Branch,Commit Hash,Author,CommitDate,Message"
    } > "$CSV_FILE"

    for REPO_URL in "${REPOS[@]}"; do
        echo "==============================================="
        echo "[INFO] Processing repo: $REPO_URL"

        # 取得 repo 簡名 (平台名稱: NXP, NVIDIA, Qualcomm, Rockchip, AIM_Linux_BSP_Launcher)
        PLATFORM=$(basename "$REPO_URL")

        # 建立平台資料夾
        mkdir -p "$PLATFORM"

        # 取得所有 branch 名稱（只要 _develop）
        branches=$(git ls-remote --heads "$REPO_URL" | awk '{print $2}' | sed 's|refs/heads/||' | grep "_develop")

        if [ -z "$branches" ]; then
            echo "[INFO] No branch found with '_develop' in $PLATFORM."
            continue
        fi

        # 逐一 clone
        for branch in $branches; do
            FOLDER="$PLATFORM/$branch"
            if [ ! -d "$FOLDER" ]; then
                echo "[INFO] Cloning $branch into folder $FOLDER ..."
                git clone --branch "$branch" --single-branch "$REPO_URL" "$FOLDER"
            else
                echo "[INFO] Updating existing branch $branch ..."
                (cd "$FOLDER" && git fetch origin "$branch" && git checkout "$branch" && git pull)
            fi

            # 取得最新 commit 資訊
            COMMIT_INFO=$(cd "$FOLDER" && git log -1 --pretty=format:"%H|%an|%ad|%s" --date=short)
            COMMIT_HASH=$(echo "$COMMIT_INFO" | cut -d"|" -f1)
            COMMIT_AUTHOR=$(echo "$COMMIT_INFO" | cut -d"|" -f2)
            COMMIT_DATE=$(echo "$COMMIT_INFO" | cut -d"|" -f3)
            COMMIT_MSG=$(echo "$COMMIT_INFO" | cut -d"|" -f4-)

            # 寫入 CSV
            echo "$PLATFORM,$branch,$COMMIT_HASH,$COMMIT_AUTHOR,$COMMIT_DATE,\"$COMMIT_MSG\"" >> "$CSV_FILE"
        done
    done

    echo "[INFO] All repos processed. CSV saved to $CSV_FILE"

    popd
}

# Compare the daily snapshot (CSV) with the latest official tags; any failure fails the daily build
function generate_release_status()
{
    echo "[ADV] generate release status"
    STATUS_WORK=$(mktemp -d) || return 1
    # the clones hold private history; remove them even if the build is cancelled
    trap 'rm -rf "$STATUS_WORK"' EXIT

    # Lightweight clones with all branches and tags; outside $RELEASE_FOLDER so they are not packaged
    local REPO_URL
    for REPO_URL in "${REPOS[@]}"; do
        if ! git clone --filter=blob:none --no-checkout "$REPO_URL" "$STATUS_WORK/$(basename "$REPO_URL")"; then
            rm -rf "$STATUS_WORK"
            return 1
        fi
    done

    local STATUS_FILE="${OUTPUT_DIR}/${RELEASE_FOLDER}_release_status.json"
    python3 -I "${SCRIPT_DIR}/gen_release_status.py" \
        --workdir "$STATUS_WORK" \
        --csv "${CURR_PATH}/${RELEASE_FOLDER}.csv" \
        --output "$STATUS_FILE"
    local RET=$?
    rm -rf "$STATUS_WORK"
    trap - EXIT
    [ $RET -eq 0 ] && generate_md5 "$STATUS_FILE"
    return $RET
}

function generate_md5()
{
	FILENAME=$1

	if [ -e $FILENAME ]; then
		MD5_SUM=`md5sum -b $FILENAME | cut -d ' ' -f 1`
		echo $MD5_SUM > $FILENAME.md5
	fi
}

function prepare_and_copy_files()
{
	echo "[ADV] creating $RELEASE_FOLDER.tgz"

	tar czf $RELEASE_FOLDER.tgz $RELEASE_FOLDER
	rm -rf $RELEASE_FOLDER
	generate_md5 $RELEASE_FOLDER.tgz
	generate_md5 $RELEASE_FOLDER.csv
	mv -f $RELEASE_FOLDER.tgz* $OUTPUT_DIR
	mv -f $RELEASE_FOLDER.csv* $OUTPUT_DIR
}

# ================
#  Main procedure
# ================

# Make storage folder
if [ -e $OUTPUT_DIR ] ; then
	echo "[ADV] $OUTPUT_DIR had already been created"
else
	echo "[ADV] mkdir $OUTPUT_DIR"
	mkdir -p $OUTPUT_DIR
fi

get_source_code_and_gen_csv_file
if ! generate_release_status; then
	echo "[ERROR] generate release status failed"
	exit 1
fi
prepare_and_copy_files

cd $CURR_PATH
echo "[ADV] build script done!"
