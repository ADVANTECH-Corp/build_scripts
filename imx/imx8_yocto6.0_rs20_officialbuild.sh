#!/bin/bash

# FILE: imx8_yocto6.0_rs20_officialbuild.sh
# PURPOSE: Auto build Yocto image on Azure pipeline

set -Eeuo pipefail

declare -g SCRIPT_VERSION="2.0.0"
declare -g BSP_URL="${BSP_URL:-}"
declare -g BSP_BRANCH="${BSP_BRANCH:-}"
declare -g BSP_XML="${BSP_XML:-default.xml}"
declare -g DATE="${DATE:-${BUILD_DATE:-$(date +%Y%m%d)}}"
declare -g STORED="${STORED:-./stored}"
declare -g CHIP_NAME="${CHIP_NAME:-imx8mm}"
declare -g OS_DISTRO="${OS_DISTRO:-yocto}"
declare -g KERNEL_VERSION="${VERSION_KERNEL:-${KERNEL_VERSION:-6.6.36}}"
declare -g SDK_VERSION="${VERSION_SDK:-${SDK_VERSION:-6.0}}"
declare -g RELEASE_VERSION="${RELEASE_VERSION:-1.0.}"
declare -g PROJECT="${PROJECT:-}"
declare -g PROJECT_LIST="${PROJECT_LIST:-}"
declare -g YOCTO_DISTRO="${YOCTO_DISTRO:-fsl-imx-xwayland}"
declare -g YOCTO_IMAGE="${YOCTO_IMAGE:-imx-image-full}"
declare -g ENABLE_SPDX="${ENABLE_SPDX:-false}"

declare -g VERSION_K="" VERSION_M="" VERSION_P=""
declare -g VERSION_K_LAST="" VERSION_M_LAST="" VERSION_P_LAST=""
declare -g ADV_VERSION=""
declare -g MACHINE_NAME=""
declare -g BUILD_DIR=""
declare -g RAM_SIZE="all" STORAGE="all"
declare -g FIRST_PROJECT="true"
declare -g CURR_PATH="$PWD"
declare -g ROOT_DIR="${OS_DISTRO}_${DATE}"
declare -g YOCTO_DIR="yocto_bsp"
declare -g META_ADV_DIR="sources/meta-advantech"

readonly REQUIRED_VARS=(
    "BSP_URL" "BSP_BRANCH" "BSP_XML"
    "DATE" "STORED"
    "SDK_VERSION" "OS_DISTRO" "CHIP_NAME"
    "PROJECT" "PROJECT_LIST"
)

function get_timestamp() { date '+%Y-%m-%d %H:%M:%S'; }
function log_info()      { echo "[ADV][$(get_timestamp)] INFO: $1"; }
function log_warning()   { echo "[ADV][$(get_timestamp)] WARNING: $1"; }
function log_error()     { echo "[ADV][$(get_timestamp)] ERROR: $1"; }
function log_success()   { echo "[ADV][$(get_timestamp)] SUCCESS: $1"; }

function handle_error() {
    local exit_code=$?
    trap - ERR
    log_error "Command failed at line $1: $2 (exit code: $exit_code)"
    exit $exit_code
}
trap 'handle_error ${LINENO} "$BASH_COMMAND"' ERR

function safe_cd() {
    cd "$1" || { log_error "Failed to enter directory: $1"; return 1; }
}

function validate_environment() {
    local missing_vars=()
    set +u
    for var in "${REQUIRED_VARS[@]}"; do
        [[ -z "${!var}" ]] && missing_vars+=("$var")
    done
    set -u
    [[ ${#missing_vars[@]} -gt 0 ]] && { log_error "Required variables not set: ${missing_vars[*]}"; return 1; }
    ENABLE_SPDX="${ENABLE_SPDX,,}"
    case "$ENABLE_SPDX" in
        "true"|"false") log_info "Valid ENABLE_SPDX: $ENABLE_SPDX" ;;
        *) log_error "Invalid ENABLE_SPDX '$ENABLE_SPDX'. Must be 'true' or 'false'"; return 1 ;;
    esac
    log_success "All required environment variables are set"
}

function create_root_dir() {
    local target_dir="$CURR_PATH/$ROOT_DIR"
    mkdir -p "$target_dir"
    safe_cd "$target_dir"
}

function get_first_project() {
    local idx=0
    for _ in $PROJECT_LIST; do
        ((idx++)) || true
    done
    [[ $idx -gt 1 ]] && FIRST_PROJECT="false" || FIRST_PROJECT="true"
    log_info "First project flag: $FIRST_PROJECT (PROJECT=$PROJECT)"
}

function get_source_code() {
    log_info "Fetching $CHIP_NAME $OS_DISTRO Yocto source code via repo"
    safe_cd "$CURR_PATH/$ROOT_DIR"
    if [[ "$FIRST_PROJECT" != "true" ]]; then
        log_info "Reusing existing Yocto source code"
        return 0
    fi
    mkdir -p "$YOCTO_DIR"
    safe_cd "$YOCTO_DIR"
    if [[ ! -d ".repo" ]]; then
        repo init -u "$BSP_URL" -b "$BSP_BRANCH" -m "$BSP_XML"
    fi
    repo sync -j"$(nproc)"
    repo forall -c 'git checkout -B local' || true
    safe_cd "$CURR_PATH"
    log_success "Yocto source code preparation completed"
}

function get_adv_version() {
    # 从 Azure Pipeline 环境变量 (RELEASE_RELEASENAME / BUILD_BUILDNUMBER 等) 提取 release- 后的数字
    local pipeline_name="${RELEASE_RELEASENAME:-${BUILD_BUILDNUMBER:-${PIPELINE_NAME:-}}}"
    local suffix_num=""

    shopt -s nocasematch
    if [[ "$pipeline_name" =~ release-([0-9]+) ]]; then
        suffix_num="${BASH_REMATCH[1]}"
    elif [[ "$pipeline_name" =~ ([0-9]+)$ ]]; then
        suffix_num="${BASH_REMATCH[1]}"
    else
        log_warning "Could not extract release suffix from '${pipeline_name}', defaulting to 0"
        suffix_num="0"
    fi

    # 确保 RELEASE_VERSION 末尾带点 (如 1.0.)
    local base_ver="$RELEASE_VERSION"
    [[ "$base_ver" != *. ]] && base_ver="${base_ver}."

    shopt -u nocasematch
    ADV_VERSION="${base_ver}${suffix_num}"
    log_info "Pipeline run: '${pipeline_name}' -> New ADV_VERSION: ${ADV_VERSION}"
}

function init_global_variable() {
    MACHINE_NAME="${CHIP_NAME}${PROJECT}"
    BUILD_DIR="build_${PROJECT}"
    OUTPUT_DIR="${CURR_PATH}/${STORED}/${DATE}/v${SDK_VERSION}.${ADV_VERSION}"
    VER_TAG="${PROJECT}_${OS_DISTRO}_v${ADV_VERSION}_kernel-${KERNEL_VERSION}_${CHIP_NAME}"
    VER_IMAGE="${VER_TAG}_${RAM_SIZE}_${STORAGE}_${DATE}.img"
    VER_IMAGE_WIC="${VER_TAG}_${RAM_SIZE}_${STORAGE}_${DATE}_sdcard.wic"
    log_success "Initialized for MACHINE=$MACHINE_NAME"
}

function dump_global_variable() {
    log_info "Build Configuration: MACHINE=$MACHINE_NAME, VER_TAG=$VER_TAG, OUTPUT_DIR=$OUTPUT_DIR, ENABLE_SPDX=$ENABLE_SPDX"
}

function create_output_dir() {
    safe_cd "$CURR_PATH"
    mkdir -p "$OUTPUT_DIR/${PROJECT}/image" "$OUTPUT_DIR/${PROJECT}/others"
}

function generate_oeminfo() {
    local oem_dir="$CURR_PATH/$ROOT_DIR/$YOCTO_DIR/$META_ADV_DIR/recipes-adv/oeminfo/files/${MACHINE_NAME}"
    local oem_file="$oem_dir/OEMinfo.ini"
    mkdir -p "$oem_dir"
    cat > "$oem_file" << INNER_EOF
[General]
Manufacturer: Advantech, Inc.
Support_URL:  https://advantech.com

[AIM_Linux_Release]
Platform_Name:     NXP
Chip_Name:         ${CHIP_NAME}
Product_Name:      ${PROJECT}
OS_Distro:         ${OS_DISTRO}
Image_Version:     V${SDK_VERSION}.${ADV_VERSION}
Kernel_Version:    ${KERNEL_VERSION}
Build_Date:        ${DATE}
INNER_EOF
    log_success "OEMinfo.ini generated at $oem_file"
}

function build_linux_images() {
    local start_time=$(date +%s)
    log_info "Starting Yocto build for MACHINE=$MACHINE_NAME..."
    safe_cd "$CURR_PATH/$ROOT_DIR/$YOCTO_DIR"

    set +u
    MACHINE="$MACHINE_NAME" DISTRO="$YOCTO_DISTRO" EULA=1 source ./imx-setup-release.sh -b "$BUILD_DIR"
    set -u

    local adv_layer_dir
    adv_layer_dir=$(find ../sources/meta-advantech -maxdepth 3 -name "layer.conf" -exec dirname {} \; 2>/dev/null | xargs -r dirname | head -n 1)
    if [[ -z "$adv_layer_dir" ]]; then
        log_error "No conf/layer.conf found under ../sources/meta-advantech! Check if repo manifest synced it properly."
        return 1
    fi
    if ! bitbake-layers show-layers | grep -q "$(basename "$adv_layer_dir")"; then
        bitbake-layers add-layer "$adv_layer_dir"
    fi

    if ! grep -q "ADV_IMAGE_VERSION" conf/local.conf; then
        echo "ADV_IMAGE_VERSION = \"V${SDK_VERSION}.${ADV_VERSION}\"" >> conf/local.conf
    else
        sed -i "s/^ADV_IMAGE_VERSION.*/ADV_IMAGE_VERSION = \"V${SDK_VERSION}.${ADV_VERSION}\"/" conf/local.conf
    fi

    if [[ "$ENABLE_SPDX" == "false" ]]; then
        log_info "ENABLE_SPDX is false, disabling create-spdx / SBOM generation..."
        if ! grep -q "create-spdx" conf/local.conf; then
            echo 'INHERIT:remove = "create-spdx create-spdx-2.2 create-spdx-3.0"' >> conf/local.conf
        fi
    else
        log_info "ENABLE_SPDX is true, keeping default Yocto SPDX/SBOM behavior"
        sed -i '/INHERIT:remove.*create-spdx/d' conf/local.conf
    fi

    bitbake "$YOCTO_IMAGE"
    log_success "Yocto build completed in $(($(date +%s) - start_time)) seconds"
}

function generate_md5() {
    md5sum -b "$1" | cut -d ' ' -f 1 > "${1}.md5"
}

function prepare_image_package() {
    safe_cd "$CURR_PATH"
    local deploy_dir="$CURR_PATH/$ROOT_DIR/$YOCTO_DIR/build_${PROJECT}/tmp/deploy/images/$MACHINE_NAME"
    local img_file
    img_file=$(find -L "$deploy_dir" -maxdepth 1 -type f \( -name "${YOCTO_IMAGE}-${MACHINE_NAME}*.wic.zst" -o -name "${YOCTO_IMAGE}-${MACHINE_NAME}*.wic.bz2" -o -name "${YOCTO_IMAGE}-${MACHINE_NAME}*.wic" \) | head -n 1)

    rm -rf "$VER_IMAGE" && mkdir -p "$VER_IMAGE"
    if [[ -n "$img_file" && -f "$img_file" ]]; then
        local ext="${img_file##*.wic}"
        local target_name="${VER_IMAGE_WIC}${ext}"
        log_info "Found deployed image: $img_file -> $target_name"
        cp -L "$img_file" "$VER_IMAGE/$target_name"
        generate_md5 "$VER_IMAGE/$target_name"
    else
        log_error "Deployed Yocto image not found in $deploy_dir"
        return 1
    fi

    tar czf "${VER_IMAGE}.tgz" "$VER_IMAGE"
    generate_md5 "${VER_IMAGE}.tgz"
}

function copy_image_to_storage() {
    safe_cd "$CURR_PATH"
    mv -f "${VER_IMAGE}.tgz" "${VER_IMAGE}.tgz.md5" "$OUTPUT_DIR/${PROJECT}/image/"
    rm -rf "$VER_IMAGE"
    log_success "Images copied to storage"
}

function copy_manifest_to_storage() {
    safe_cd "$CURR_PATH/$ROOT_DIR/$YOCTO_DIR"
    repo manifest -r -o "$OUTPUT_DIR/${PROJECT}/others/${VER_TAG}_manifest.xml"
}

function get_auth_repo_url() {
    local repo_path="$1"
    local git_token="${PUB_GIT_AZURE_TOKEN:-${SYSTEM_ACCESSTOKEN:-}}"
    local domain="dev"
    domain="${domain}.azure"
    domain="${domain}.com"

    if [[ -z "$git_token" ]]; then
        echo "https://${domain}/${repo_path}"
    elif [[ "$git_token" == http* ]]; then
        local base="${git_token%/}"
        echo "${base}/${repo_path}"
    else
        echo "https://pat:${git_token}@${domain}/${repo_path}"
    fi
}

function safe_git_push() {
    local repo_path="$1"
    local refspec="$2"
    local auth_url
    auth_url=$(get_auth_repo_url "$repo_path")
    git push "$auth_url" "$refspec"
}

function push_tag_to_repo() {
    local repo_dir="$1"
    local repo_path="$2"
    safe_cd "$repo_dir"
    if git rev-parse "$VER_TAG" >/dev/null 2>&1; then
        local suffix=$(($(git tag -l "${VER_TAG}_old*" | wc -l) + 1))
        local new_tag="${VER_TAG}_old_$(printf "%03d" "$suffix")"
        git tag -a "$new_tag" "$(git rev-parse "$VER_TAG^{}")" -m "[Renamed] Original tag: $VER_TAG"
        safe_git_push "$repo_path" "$new_tag"
        git tag -d "$VER_TAG"
        safe_git_push "$repo_path" ":$VER_TAG" || true
    fi
    git tag -a "$VER_TAG" -m "[Official Release] $VER_TAG"
    safe_git_push "$repo_path" "$VER_TAG"
    log_success "Tag $VER_TAG pushed to $repo_path"
}

function commit_manifest_and_version() {
    log_info "Committing ${VER_TAG}.xml to adv-arm-yocto-bsp root ($BSP_BRANCH)..."
    local manifest_repo_dir="$CURR_PATH/$ROOT_DIR/adv_manifest_repo"
    local bsp_repo_path="AIM-Linux/adv-arm-yocto-bsp/_git/adv-arm-yocto-bsp"
    local clone_url
    clone_url=$(get_auth_repo_url "$bsp_repo_path")

    rm -rf "$manifest_repo_dir"
    git clone -b "$BSP_BRANCH" "$clone_url" "$manifest_repo_dir"
    safe_cd "$manifest_repo_dir"

    cp "$OUTPUT_DIR/${PROJECT}/others/${VER_TAG}_manifest.xml" "./${VER_TAG}.xml"
    git add "./${VER_TAG}.xml"

    if git commit -m "[Official Release] ${VER_TAG}"; then
        safe_git_push "$bsp_repo_path" "HEAD:$BSP_BRANCH"
        log_success "Pushed ${VER_TAG}.xml to adv-arm-yocto-bsp"
    else
        log_info "No changes to commit in adv-arm-yocto-bsp"
    fi
}

function commit_tag() {
    log_info "Tagging both adv-arm-yocto-bsp and meta-advantech-nxp..."
    push_tag_to_repo "$CURR_PATH/$ROOT_DIR/adv_manifest_repo" "AIM-Linux/adv-arm-yocto-bsp/_git/adv-arm-yocto-bsp"
    push_tag_to_repo "$CURR_PATH/$ROOT_DIR/$YOCTO_DIR/$META_ADV_DIR" "AIM-Linux/meta-advantech-nxp/_git/meta-advantech-nxp"
}

function upload_to_azure_blob() {
    log_info "Uploading build artifacts to Azure Blob Storage..."
    safe_cd "$CURR_PATH"
    local blob_root="${PUB_BLOB_OFFICIAL_BUILD_ROOT:-${PUB_BLOB_AIM_LINUX_RELEASE_BUILD_ROOT:-}}"
    local blob_token="${PUB_BLOB_OFFICIAL_BUILD_ROOT_TOKEN:-${PUB_BLOB_AIM_LINUX_RELEASE_BUILD_ROOT_TOKEN:-}}"
    if [[ -z "$blob_root" || -z "$blob_token" ]]; then
        log_warning "Azure Blob URL or Token not set, skipping upload"
        return 0
    fi
    [[ "$blob_token" != \?* ]] && blob_token="?${blob_token}"
    local dest_url="${blob_root}/${CHIP_NAME}/${OS_DISTRO}/${DATE}/v${SDK_VERSION}.${ADV_VERSION}${blob_token}"
    if command -v azcopy >/dev/null 2>&1; then
        azcopy copy "${OUTPUT_DIR}/${PROJECT}" "$dest_url" --recursive=true
        log_success "Uploaded to Azure Blob successfully"
    else
        log_error "azcopy command not found!"
        return 1
    fi
}

function main() {
    validate_environment
    create_root_dir
    get_first_project
    for step in get_source_code get_adv_version init_global_variable dump_global_variable create_output_dir generate_oeminfo build_linux_images prepare_image_package copy_image_to_storage copy_manifest_to_storage commit_manifest_and_version commit_tag upload_to_azure_blob; do
        echo "[ADV][$PROJECT] === Step: $step ==="
        "$step"
    done
    log_success "All Yocto projects built successfully!"
}

main
exit 0
