#!/usr/bin/env bash
# Build qca_cld3_qca6490.ko (monitor-mode frame injection) against the
# kernel just built in this job, so vermagic/CRC/CFI match exactly.
set -euo pipefail

source config/marble.env

KERNEL_DIR="${KERNEL_DIR:-kernel-source}"
MODULES_REPO="${WIFI_MODULES_REPO:-https://github.com/aosp-pablo/android_kernel_xiaomi_sm8450-modules.git}"
MODULES_REF="${WIFI_MODULES_REF:-17}"
PATCH_FILE="${WIFI_PATCH_FILE:-patches/wifi/qca6490-injection.patch}"
MODULES_DIR="${WIFI_MODULES_DIR:-wifi-modules}"
OUT_WIFI="${WIFI_OUT_DIR:-wifi-module-out}"
JOBS="${JOBS:-$(nproc)}"

if [[ -n "${ANDROID_CLANG_BIN:-}" ]]; then
  export PATH="${ANDROID_CLANG_BIN}:${PATH}"
fi
if [[ "${USE_CCACHE:-true}" == "true" ]] && command -v ccache >/dev/null 2>&1; then
  CC="ccache clang"
else
  CC="clang"
fi
export ARCH SUBARCH="${ARCH}"

kernel_abs="$(cd "${KERNEL_DIR}" && pwd)"
out_abs="${kernel_abs}/${OUT_DIR}"

if [[ ! -s "${out_abs}/.config" ]]; then
  echo "::error::kernel .config not found at ${out_abs}/.config (build the Image first)"
  exit 1
fi

# 1) Clone the vendor modules tree and apply the injection patch.
rm -rf "${MODULES_DIR}"
git clone --depth 1 --branch "${MODULES_REF}" "${MODULES_REPO}" "${MODULES_DIR}"
git -C "${MODULES_DIR}" apply --whitespace=nowarn "$(pwd)/${PATCH_FILE}"
echo "Applied ${PATCH_FILE} to ${MODULES_REPO}@${MODULES_REF}"

# 2) Build in-tree modules so Module.symvers carries cnss2/icnss2 CRCs
#    (qcacld imports symbols from them). Image-only builds skip this.
make -C "${kernel_abs}" -j"${JOBS}" O="${out_abs}" ARCH="${ARCH}" \
  LLVM=1 LLVM_IAS=1 CC="${CC}" modules

# Extra symvers must carry only module exports (cnss2/icnss2): the kernel
# Module.symvers also lists vmlinux exports, which modpost then sees twice.
grep -v "	vmlinux	" "${out_abs}/Module.symvers" > "${out_abs}/Module.symvers.wifi" || true

# 3) Build only the qca6490 WLAN module.
WLAN="$(pwd)/${MODULES_DIR}/qcom/opensource/wlan"
make -C "${kernel_abs}" -j"${JOBS}" O="${out_abs}" ARCH="${ARCH}" \
  LLVM=1 LLVM_IAS=1 CC="${CC}" \
  M="${WLAN}/qcacld-3.0/.qca6490" modules \
  WLAN_ROOT="${WLAN}/qcacld-3.0/.qca6490" \
  WLAN_COMMON_ROOT=cmn \
  WLAN_COMMON_INC="${WLAN}/qcacld-3.0/cmn" \
  WLAN_FW_API="${WLAN}/fw-api" \
  WLAN_PROFILE=qca6490 DYNAMIC_SINGLE_CHIP=qca6490 \
  MODNAME=qca_cld3_qca6490 DEVNAME=qca6490 \
  CONFIG_QCA_CLD_WLAN=m \
  KBUILD_EXTRA_SYMBOLS="${out_abs}/Module.symvers.wifi"

ko="$(find "${WLAN}/qcacld-3.0" -name 'qca_cld3_qca6490.ko' -print -quit)"
if [[ -z "${ko}" || ! -s "${ko}" ]]; then
  echo "::error::qca_cld3_qca6490.ko not produced"
  exit 1
fi

mkdir -p "${OUT_WIFI}"
cp "${ko}" "${OUT_WIFI}/qca_cld3_qca6490.ko"
cp "${out_abs}/.config" "${OUT_WIFI}/kernel.config"
cp "${out_abs}/Module.symvers" "${OUT_WIFI}/Module.symvers"
( cd "${OUT_WIFI}" && sha256sum qca_cld3_qca6490.ko > qca_cld3_qca6490.ko.sha256 )
if command -v llvm-readelf >/dev/null 2>&1; then
  llvm-readelf -p .modinfo "${OUT_WIFI}/qca_cld3_qca6490.ko" \
    > "${OUT_WIFI}/modinfo.txt" || true
  cat "${OUT_WIFI}/modinfo.txt" || true
fi
ls -la "${OUT_WIFI}"
echo "Wi-Fi module ready: ${OUT_WIFI}/qca_cld3_qca6490.ko"
