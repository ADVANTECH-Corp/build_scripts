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
declare -g VERSION_TYPE="${VERSION_TYPE:-}"
declare -g VERSION_FIXED="${VERSION_FIXED:-${REBUILD_LAST_VERSION:-false}}"
declare -g PROJECT="${PROJECT:-}"
declare -g PROJECT_LIST="${PROJECT_LIST:-}"
declare -g YOCTO_DISTRO="${YOCTO_DISTRO:-fsl-imx-xwayland}"
declare -g YOCTO_IMAGE="${YOCTO_IMAGE:-imx-image-full}"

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
    "VERSION_TYPE" "VERSION_FIXED"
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

    VERSION_TYPE="${VERSION_TYPE,,}"
    case "$VERSION_TYPE" in
        "ga"|"beta"|"alpha") log_info "Valid VERSION_TYPE: $VERSION_TYPE" ;;
        *) log_error "Invalid VERSION_TYPE '$VERSION_TYPE'"; return 1 ;;
    esac

    VERSION_FIXED="${VERSION_FIXED,,}"
    case "$VERSION_FIXED" in
        "true"|"false") log_info "Valid VERSION_FIXED: $VERSION_FIXED" ;;
        *) log_error "Invalid VERSION_FIXED '$VERSION_FIXED'"; return 1 ;;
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
    local version_file="$CURR_PATH/$ROOT_DIR/$YOCTO_DIR/$META_ADV_DIR/version/${PROJECT}"
    if [[ ! -f "$version_file" ]]; then
        VERSION_K_LAST="0"; VERSION_M_LAST="0"; VERSION_P_LAST="0"
        log_info "No previous version file found, starting from 0.0.0"
    else
        VERSION_K_LAST=$(grep -E '^VERSION_K\s*=' "$version_file" | sed -E 's/.*=\s*([0-9]+).*/\1/' | head -1)
        VERSION_M_LAST=$(grep -E '^VERSION_M\s*=' "$version_file" | sed -E 's/.*=\s*([0-9]+).*/\1/' | head -1)
        VERSION_P_LAST=$(grep -E '^VERSION_P\s*=' "$version_file" | sed -E 's/.*=\s*([0-9]+).*/\1/' | head -1)
    fi

    case $VERSION_TYPE in
        "ga")
            VERSION_K=$([[ "$VERSION_FIXED" == "true" ]] && echo "$VERSION_K_LAST" || echo $((VERSION_K_LAST + 1)))
            [[ "$VERSION_K" == "0" ]] && VERSION_K="1"
            VERSION_M="0"; VERSION_P="0"
            ;;
        "beta")
            VERSION_K="$VERSION_K_LAST"
            VERSION_M=$([[ "$VERSION_FIXED" == "true" ]] && echo "$VERSION_M_LAST" || echo $((VERSION_M_LAST + 1)))
            [[ "$VERSION_M" == "0" ]] && VERSION_M="1"
            VERSION_P="0"
            ;;
        "alpha")
            VERSION_K="$VERSION_K_LAST"; VERSION_M="$VERSION_M_LAST"
            VERSION_P=$([[ "$VERSION_FIXED" == "true" ]] && echo "$VERSION_P_LAST" || echo $((VERSION_P_LAST + 1)))
            [[ "$VERSION_P" == "0" ]] && VERSION_P="1"
            ;;
    esac
    ADV_VERSION="${VERSION_K}.${VERSION_M}.${VERSION_P}"
    log_info "New version for ${PROJECT}: $ADV_VERSION"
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
    log_info "Build Configuration: MACHINE=$MACHINE_NAME, VER_TAG=$VER_TAG, OUTPUT_DIR=$OUTPUT_DIR"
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
Support_URL:  ://advantech.com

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

function safe_git_push() {
    local remote_server="$1"
    local refspec="$2"
    local git_token="${PUB_GIT_AZURE_TOKEN:-${SYSTEM_ACCESSTOKEN:-}}"
    if [[ -n "$git_token" ]]; then
        local b64_token=$(printf ":%s" "$git_token" | base64 -w 0)
        git -c http.extraheader="AUTHORIZATION: Basic ${b64_token}" push "$remote_server" "$refspec"
    else
        git push "$remote_server" "$refspec"
    fi
}

function commit_manifest_and_version() {
    safe_cd "$CURR_PATH/$ROOT_DIR/$YOCTO_DIR/$META_ADV_DIR"
    if [[ "${VERSION_FIXED}" == "false" ]]; then
        mkdir -p version
        printf "VERSION_K = %s\nVERSION_M = %s\nVERSION_P = %s\n" "$VERSION_K" "$VERSION_M" "$VERSION_P" > "version/${PROJECT}"
        git add "version/${PROJECT}"
    fi
    local remote_server=$(git remote -v | grep push | awk '{print $1}' | head -1)
    if git commit -m "[Official Release] ${VER_TAG}"; then
        safe_git_push "$remote_server" "HEAD:$BSP_BRANCH"
    fi
}

function commit_tag() {
    safe_cd "$CURR_PATH/$ROOT_DIR/$YOCTO_DIR/$META_ADV_DIR"
    local remote_server=$(git remote -v | grep push | awk '{print $1}' | head -1)
    if git rev-parse "$VER_TAG" >/dev/null 2>&1; then
        local suffix=$(($(git tag -l "${VER_TAG}_old*" | wc -l) + 1))
        local new_tag="${VER_TAG}_old_$(printf "%03d" "$suffix")"
        git tag -a "$new_tag" "$(git rev-parse "$VER_TAG^{}")" -m "[Renamed] Original tag: $VER_TAG"
        safe_git_push "$remote_server" "$new_tag"
        git tag -d "$VER_TAG"
        safe_git_push "$remote_server" ":$VER_TAG" || true
    fi
    git tag -a "$VER_TAG" -m "[Official Release] $VER_TAG"
    safe_git_push "$remote_server" "$VER_TAG"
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
