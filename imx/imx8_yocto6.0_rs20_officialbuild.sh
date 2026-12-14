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
declare -g RELEASE_VERSION="${RELEASE_VERSION:-1.0.0}"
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
    # 直接使用外部传入的 RELEASE_VERSION（未传入则默认 1.0.0，自动剥离前缀 v/V）
    local ver="${RELEASE_VERSION#[vV]}"
    # 若外部 $VERSION_NUMBER 为空导致传入的是 "1.0."，自动补 0 避免格式非法
    [[ "$ver" == *. ]] && ver="${ver}0"
    ADV_VERSION="$ver"
    log_info "Using RELEASE_VERSION -> ADV_VERSION: ${ADV_VERSION}"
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
    mkdir -p "$OUTPUT_DIR/${PROJECT}/image" "$OUTPUT_DIR/${PROJECT}/bsp" "$OUTPUT_DIR/${PROJECT}/others"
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

    if ! grep -q "RM_WORK_EXCLUDE" conf/local.conf; then
        echo 'RM_WORK_EXCLUDE += "u-boot-imx linux-imx"' >> conf/local.conf
    fi

    bitbake "$YOCTO_IMAGE"
    log_success "Yocto build completed in $(($(date +%s) - start_time)) seconds"
}

function generate_md5() {
    md5sum -b "$1" | cut -d ' ' -f 1 > "${1}.md5"
}

function prepare_image_package() {
    safe_cd "$CURR_PATH"
    local yocto_build="$CURR_PATH/$ROOT_DIR/$YOCTO_DIR/build_${PROJECT}"
    local deploy_dir="$yocto_build/tmp/deploy/images/$MACHINE_NAME"
    local base_prefix="${VER_TAG}_${RAM_SIZE}_${STORAGE}_${DATE}"
    local no_ram_prefix="${VER_TAG}_${STORAGE}_${DATE}"

    # 1. [image/] 主镜像 (.wic.zst / .wic) + .wic.bmap
    local img_file
    img_file=$(find -L "$deploy_dir" -maxdepth 1 -type f \( -name "${YOCTO_IMAGE}-${MACHINE_NAME}*.wic.zst" -o -name "${YOCTO_IMAGE}-${MACHINE_NAME}*.wic.bz2" -o -name "${YOCTO_IMAGE}-${MACHINE_NAME}*.wic" \) | head -n 1)

    rm -rf "$VER_IMAGE" && mkdir -p "$VER_IMAGE"
    if [[ -n "$img_file" && -f "$img_file" ]]; then
        local ext="${img_file##*.wic}"
        local target_name="${VER_IMAGE_WIC}${ext}"
        log_info "Found deployed image: $img_file -> $target_name"
        cp -L "$img_file" "$VER_IMAGE/$target_name"
        generate_md5 "$VER_IMAGE/$target_name"

        local bmap_file
        bmap_file=$(find -L "$deploy_dir" -maxdepth 1 -type f -name "${YOCTO_IMAGE}-${MACHINE_NAME}*.wic.bmap" | head -n 1)
        if [[ -n "$bmap_file" && -f "$bmap_file" ]]; then
            cp -L "$bmap_file" "$VER_IMAGE/${VER_IMAGE_WIC}.bmap"
            generate_md5 "$VER_IMAGE/${VER_IMAGE_WIC}.bmap"
        fi
    else
        log_error "Deployed Yocto image not found in $deploy_dir"
        return 1
    fi
    tar czf "${VER_IMAGE}.tgz" "$VER_IMAGE"
    generate_md5 "${VER_IMAGE}.tgz"

    # 2. [bsp/] 打包已打好补丁的 Kernel 与 U-Boot 源码（兼容 Yocto 6.0 sources/、git/、source/ 目录结构）
    local bsp_src_pkg="${no_ram_prefix}_bsp"
    rm -rf "$bsp_src_pkg" && mkdir -p "$bsp_src_pkg"

    local work_mach_dir="$yocto_build/tmp/work/${MACHINE_NAME}-poky-linux"
    local ksrc_dir="$yocto_build/tmp/work-shared/${MACHINE_NAME}/kernel-source"
    if [[ ! -d "$ksrc_dir" ]] && compgen -G "$work_mach_dir/linux-*" > /dev/null; then
        ksrc_dir=$(find "$work_mach_dir"/linux-* -maxdepth 4 -type f -name "Kbuild" ! -path "*/recipe-sysroot*" -exec dirname {} \; -quit 2>/dev/null || true)
    fi

    local usrc_dir=""
    if compgen -G "$work_mach_dir/u-boot-*" > /dev/null; then
        usrc_dir=$(find "$work_mach_dir"/u-boot-* -maxdepth 4 -type f -name "Kbuild" ! -path "*/recipe-sysroot*" -exec dirname {} \; -quit 2>/dev/null || true)
    fi

    if [[ -n "$ksrc_dir" && -d "$ksrc_dir" ]]; then
        log_info "Archiving Linux kernel source from $ksrc_dir..."
        tar --exclude=".git" -czf "$bsp_src_pkg/linux-imx.tgz" -C "$(dirname "$ksrc_dir")" "$(basename "$ksrc_dir")"
    else
        log_warning "Linux kernel source directory not found in $yocto_build/tmp/work!"
    fi

    if [[ -n "$usrc_dir" && -d "$usrc_dir" ]]; then
        log_info "Archiving U-Boot source from $usrc_dir..."
        tar --exclude=".git" -czf "$bsp_src_pkg/u-boot-imx.tgz" -C "$(dirname "$usrc_dir")" "$(basename "$usrc_dir")"
    else
        log_warning "U-Boot source directory not found in $yocto_build/tmp/work!"
    fi
    if [[ -n "$(ls -A "$bsp_src_pkg" 2>/dev/null)" ]]; then
        tar czf "${bsp_src_pkg}.tgz" "$bsp_src_pkg"
        generate_md5 "${bsp_src_pkg}.tgz"
    fi
    rm -rf "$bsp_src_pkg"

    # 3. [others/] 独立 U-Boot 烧录文件 (imx-boot)
    local boot_pkg="${base_prefix}_imx-boot"
    rm -rf "$boot_pkg" && mkdir -p "$boot_pkg"
    if compgen -G "$deploy_dir/imx-boot-${MACHINE_NAME}*" > /dev/null; then
        cp -L "$deploy_dir"/imx-boot-${MACHINE_NAME}* "$boot_pkg/"
        tar czf "${boot_pkg}.tgz" "$boot_pkg"
        generate_md5 "${boot_pkg}.tgz"
    fi
    rm -rf "$boot_pkg"

    # 4. [others/] 独立 Kernel Image 与设备树 (.dtb)
    local dtb_pkg="${base_prefix}_kernel_dtb"
    rm -rf "$dtb_pkg" && mkdir -p "$dtb_pkg"
    [[ -e "$deploy_dir/Image" ]] && cp -L "$deploy_dir/Image" "$dtb_pkg/"
    if compgen -G "$deploy_dir/*.dtb" > /dev/null; then
        for dtb_item in "$deploy_dir"/*.dtb; do
            # 跳过带时间戳的重复副本，保留标准短名 .dtb（并解引用软链接）
            [[ "$(basename "$dtb_item")" =~ -[0-9]{14}\.dtb$ ]] && continue
            [[ "$(basename "$dtb_item")" == *"-${MACHINE_NAME}.dtb" ]] && continue
            cp -L "$dtb_item" "$dtb_pkg/"
        done
        log_info "Packaged DTBs: $(ls -1 "$dtb_pkg"/*.dtb 2>/dev/null | xargs -r -n1 basename | tr '\n' ' ')"
    else
        log_warning "No .dtb files found in $deploy_dir"
    fi
    if [[ -n "$(ls -A "$dtb_pkg" 2>/dev/null)" ]]; then
        tar czf "${dtb_pkg}.tgz" "$dtb_pkg"
        generate_md5 "${dtb_pkg}.tgz"
    fi
    rm -rf "$dtb_pkg"

    # 5. [others/] 内核模块包 (modules)
    local mod_file
    mod_file=$(find -L "$deploy_dir" -maxdepth 1 -type f -name "modules-${MACHINE_NAME}*.tgz" | head -n 1)
    if [[ -n "$mod_file" && -f "$mod_file" ]]; then
        local mod_target="${no_ram_prefix}_modules.tgz"
        cp -L "$mod_file" "$mod_target"
        generate_md5 "$mod_target"
    fi
}

function copy_image_to_storage() {
    safe_cd "$CURR_PATH"
    local base_prefix="${VER_TAG}_${RAM_SIZE}_${STORAGE}_${DATE}"
    local no_ram_prefix="${VER_TAG}_${STORAGE}_${DATE}"

    # 1. 主镜像 -> image/
    mv -f "${VER_IMAGE}.tgz" "${VER_IMAGE}.tgz.md5" "$OUTPUT_DIR/${PROJECT}/image/"
    rm -rf "$VER_IMAGE"

    # 2. BSP 源码 -> bsp/
    if [[ -f "${no_ram_prefix}_bsp.tgz" ]]; then
        mv -f "${no_ram_prefix}_bsp.tgz" "${no_ram_prefix}_bsp.tgz.md5" "$OUTPUT_DIR/${PROJECT}/bsp/"
    fi

    # 3. 散件 (imx-boot, kernel_dtb, modules) -> others/
    for extra_pkg in "${base_prefix}_imx-boot.tgz" "${base_prefix}_kernel_dtb.tgz" "${no_ram_prefix}_modules.tgz"; do
        if [[ -f "$extra_pkg" ]]; then
            mv -f "$extra_pkg" "${extra_pkg}.md5" "$OUTPUT_DIR/${PROJECT}/others/"
        fi
    done

    # 4. 同级根目录生成版本摘要 CSV（对齐参考脚本规范）
    local img_tgz="$OUTPUT_DIR/${PROJECT}/image/${VER_IMAGE}.tgz"
    local csv_file="$OUTPUT_DIR/${PROJECT}/${base_prefix}.img.csv"
    local md5_val=$(cat "${img_tgz}.md5" 2>/dev/null || echo "N/A")
    local size_byte=$(stat -c%s "$img_tgz" 2>/dev/null || echo "0")
    local size_human=$(du -h "$img_tgz" 2>/dev/null | cut -f1 || echo "0")
    local meta_hash=$(cd "$CURR_PATH/$ROOT_DIR/$YOCTO_DIR/$META_ADV_DIR" && git rev-parse --short HEAD 2>/dev/null || echo "N/A")

    cat > "$csv_file" << CSV_EOF
ESSD Software/OS Update News
OS, Yocto ${SDK_VERSION} (${OS_DISTRO})
Part Number, ${PROJECT}
Date, ${DATE}
TAG, ${VER_TAG}
Tested Platform, ${MACHINE_NAME}
MD5 Checksum, TGZ: ${md5_val}
Image Size, ${size_human}B (${size_byte} bytes)
meta-advantech-nxp, ${meta_hash}
CSV_EOF
    generate_md5 "$csv_file"

    log_success "All packages, CSV summary organized into image/, bsp/, and others/"
}

function copy_manifest_to_storage() {
    safe_cd "$CURR_PATH/$ROOT_DIR/$YOCTO_DIR"
    # 与 image/、bsp/、others/ 同级存放 ${VER_TAG}.xml（对齐参考脚本命名）
    repo manifest -r -o "$OUTPUT_DIR/${PROJECT}/${VER_TAG}.xml"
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

    cp "$OUTPUT_DIR/${PROJECT}/${VER_TAG}.xml" "./${VER_TAG}.xml"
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
