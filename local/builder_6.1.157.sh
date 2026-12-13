#!/bin/bash
set -e

# ===== 获取脚本目录 =====
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# ===== 缓存与复用工具 =====
CACHE_DIR="$SCRIPT_DIR/.build_cache"
DEPS_MARKER="$CACHE_DIR/deps_llvm20_ready"
CCACHE_DIR="${CCACHE_DIR:-$CACHE_DIR/ccache}"
mkdir -p "$CACHE_DIR" "$CCACHE_DIR"
export CCACHE_DIR
export CCACHE_MAXSIZE="${CCACHE_MAXSIZE:-20G}"
export CCACHE_COMPRESS="${CCACHE_COMPRESS:-1}"

# ===== 固定编译用户/主机（与 yml 保持一致，可用环境变量覆盖） =====
export KBUILD_BUILD_USER="${KBUILD_BUILD_USER:-build-user}"
export KBUILD_BUILD_HOST="${KBUILD_BUILD_HOST:-build-host}"

# ===== 6.1.157 源码基线（暂无 SM8650 开源，使用 SM8635/Nord 5） =====
SRC_REPO="https://github.com/OnePlusOSS/android_kernel_common_oneplus_sm8635"
SRC_BRANCH="oneplus/sm8635_b_16.0.0_nord_5"
MODULES_RAW="https://raw.githubusercontent.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_sm8635/oneplus/sm8635_b_16.0.0_nord_5"

# ===== 开启“屏蔽调试模块”时写入 CONFIG_DEBLOAT_VENDOR_MODULES 的模块列表 =====
DEBLOAT_MODULES="kernelsu,oplus_security_guard,oplus_qr_scan,oplus_score,oplus_vip_task,oplus_dns_cache,oplus_network_linkpower_module,oplus_data_module,oplus_secure_harden,oplus_security_keventupload,oplus_secure_guard_new,oplus_secure_guard,coresight_tpda,coresight_tgu,coresight_trace_noc,coresight_cti,coresight_qmi,coresight_dummy,coresight_remote_etm,coresight_tpdm,coresight_uetm,coresight_stm,coresight_tmc_sec,f_fs_ipc_log,qcom_iommu_debug,qti_battery_debug,rdbg,stm_heartbeat,stm_p_ost,stm_core,stm_ftrace,stm_console,spmi_pmic_arb_debug"

# ===== 设置自定义参数 =====
echo "===== 欧加真6.1.157 通用6.1内核本地编译脚本（源码基线 SM8635）By Coolapk@cctv18 ====="
echo ">>> 读取用户配置..."
MANIFEST=${MANIFEST:-oppo+oplus+realme}
CONFIG_FILE="$SCRIPT_DIR/builder_6.1.157.conf"

# 解析 uname -a，自动生成内核后缀与编译时间戳
parse_uname() {
  PARSED_SUFFIX=""
  PARSED_TIMESTAMP=""
  if [[ -n "${UNAME_INPUT:-}" ]]; then
    echo ">>> 检测到输入的 uname -a 信息，开始提取..."
    # 1. 自动提取内核后缀: 提取第3字段中第一个 '-' 后面的全部内容
    PARSED_SUFFIX=$(echo "$UNAME_INPUT" | awk '{print $3}' | cut -d'-' -f2-)
    # 2. 自动提取时间戳: 匹配 PREEMPT 之后至 aarch64 之前的日期部分
    PARSED_TIMESTAMP=$(echo "$UNAME_INPUT" | sed -n 's/.*PREEMPT \(.*\) aarch64.*/\1/p')
    if [[ -n "$PARSED_SUFFIX" ]]; then
      echo ">>> 解析到内核后缀: $PARSED_SUFFIX"
    else
      echo ">>> 未能解析出内核后缀，将使用默认后缀"
    fi
    if [[ -n "$PARSED_TIMESTAMP" ]]; then
      echo ">>> 解析到编译时间戳: $PARSED_TIMESTAMP"
      export KBUILD_BUILD_TIMESTAMP="$PARSED_TIMESTAMP"
    else
      echo ">>> 未解析到编译时间戳，将使用编译时刻系统时间"
    fi
  else
    echo ">>> 未输入 uname -a，将使用默认后缀与编译时间"
  fi
  CUSTOM_SUFFIX=${PARSED_SUFFIX:-android14-11-o-g00d81d97d759}
}

ask_config() {
  echo ">>> 逐项设置自定义选项..."
  read -p "直接粘贴官方内核 uname -a 输出(留空则使用默认后缀 android14-11-o-g00d81d97d759 与编译时间): " UNAME_INPUT
  read -p "是否启用susfs？(y/n，默认：y): " APPLY_SUSFS
  APPLY_SUSFS=${APPLY_SUSFS:-y}
  read -p "是否启用 KPM？(y-启用 KpatchNext独立kpm实现, n-关闭kpm，默认：n): " USE_PATCH_LINUX
  USE_PATCH_LINUX=${USE_PATCH_LINUX:-n}
  read -p "KSU分支版本(r=BakaSU, y=SukiSU Ultra, n=KernelSU Next, k=KSU, l=lkm模式(无内置KSU), 默认：r): " KSU_BRANCH
  KSU_BRANCH=${KSU_BRANCH:-r}
  read -p "是否应用 lz4 1.11.1 & zstd 1.6.0 补丁？(y/n，默认：y): " APPLY_LZ4
  APPLY_LZ4=${APPLY_LZ4:-y}
  read -p "是否启用网络功能增强优化配置？(y/n，默认：y): " APPLY_BETTERNET
  APPLY_BETTERNET=${APPLY_BETTERNET:-y}
  read -p "是否添加 BBR 等一系列拥塞控制算法？(y添加/n禁用/d默认，默认：n): " APPLY_BBR
  APPLY_BBR=${APPLY_BBR:-n}
  read -p "是否添加 Droidspaces 容器支持？(n禁用/s标准/e扩展，默认：n): " APPLY_DROIDSPACES
  APPLY_DROIDSPACES=${APPLY_DROIDSPACES:-n}
  read -p "是否启用 Droidspaces 资源限制(y/n，默认：n): " APPLY_DROIDSPACES_LIMITS
  APPLY_DROIDSPACES_LIMITS=${APPLY_DROIDSPACES_LIMITS:-n}
  read -p "是否启用三星SSG IO调度器？(y/n，默认：n，6.1.157 上未验证): " APPLY_SSG
  APPLY_SSG=${APPLY_SSG:-n}
  read -p "是否启用Re-Kernel？(y/n，默认：n): " APPLY_REKERNEL
  APPLY_REKERNEL=${APPLY_REKERNEL:-n}
  read -p "是否启用内核级基带保护？(y/n，默认：y): " APPLY_BBG
  APPLY_BBG=${APPLY_BBG:-y}
  read -p "是否应用 Unicode Bypass Fix 补丁(修复零字宽漏洞)？(y/n，默认：y): " APPLY_UNICODE_BYPASS_FIX
  APPLY_UNICODE_BYPASS_FIX=${APPLY_UNICODE_BYPASS_FIX:-y}
  read -p "是否应用杂项优化补丁(y/n，默认：y): " APPLY_MISC_OPT
  APPLY_MISC_OPT=${APPLY_MISC_OPT:-y}
  read -p "是否屏蔽调试模块（security/网络增强/CoreSight/STM 等 33 个模块）？(y/n，默认：n): " BLOCK_DEBUG_MODULES
  BLOCK_DEBUG_MODULES=${BLOCK_DEBUG_MODULES:-n}
  read -p "是否启用 ccache 编译缓存？(y/n，默认：y): " USE_CCACHE
  USE_CCACHE=${USE_CCACHE:-y}
  parse_uname
}

# 用单引号包裹配置值，便于手工编辑（值内的单引号用 '\'' 转义）
quote_value() {
  local v="$1"
  v="${v//\'/\'\\\'\'}"
  printf "'%s'" "$v"
}

save_config() {
  {
    printf '# builder_6.1.157.sh 自定义配置（脚本自动生成，可手动编辑）\n'
    printf 'MANIFEST=%s\n' "$(quote_value "$MANIFEST")"
    for var in UNAME_INPUT APPLY_SUSFS USE_PATCH_LINUX KSU_BRANCH APPLY_LZ4 APPLY_BETTERNET APPLY_BBR APPLY_DROIDSPACES APPLY_DROIDSPACES_LIMITS APPLY_SSG APPLY_REKERNEL APPLY_BBG APPLY_UNICODE_BYPASS_FIX APPLY_MISC_OPT BLOCK_DEBUG_MODULES USE_CCACHE; do
      printf '%s=%s\n' "$var" "$(quote_value "${!var}")"
    done
  } > "$CONFIG_FILE"
  echo ">>> 自定义配置已保存到 $CONFIG_FILE"
}

load_config() {
  # shellcheck disable=SC1090
  source "$CONFIG_FILE"
  MANIFEST=${MANIFEST:-oppo+oplus+realme}
  parse_uname
  echo ">>> 已加载自定义配置: $CONFIG_FILE"
}

if [[ "${1:-}" == "--reset" ]]; then
  LOAD_CONFIG=n
elif [[ -f "$CONFIG_FILE" ]]; then
  read -p "检测到已有自定义配置 $CONFIG_FILE，是否加载？(y/n，默认：y): " LOAD_CONFIG
  LOAD_CONFIG=${LOAD_CONFIG:-y}
else
  LOAD_CONFIG=n
fi

if [[ "$LOAD_CONFIG" == [yY] ]]; then
  load_config
else
  ask_config
  save_config
fi
# 兼容旧配置文件：未写 USE_CCACHE 时默认开启
USE_CCACHE=${USE_CCACHE:-y}
# 兼容旧配置文件：未写 BLOCK_DEBUG_MODULES 时默认关闭
BLOCK_DEBUG_MODULES=${BLOCK_DEBUG_MODULES:-n}

if [[ "$KSU_BRANCH" == "y" || "$KSU_BRANCH" == "Y" ]]; then
  KSU_TYPE="SukiSU Ultra"
elif [[ "$KSU_BRANCH" == "r" || "$KSU_BRANCH" == "R" ]]; then
  KSU_TYPE="BakaSU"
elif [[ "$KSU_BRANCH" == "n" || "$KSU_BRANCH" == "N" ]]; then
  KSU_TYPE="KernelSU Next"
elif [[ "$KSU_BRANCH" == "k" || "$KSU_BRANCH" == "K" ]]; then
  KSU_TYPE="KernelSU"
else
  KSU_TYPE="no KSU"
fi

echo
echo "===== 配置信息 ====="
echo "适用机型: $MANIFEST"
echo "自定义内核后缀: -$CUSTOM_SUFFIX"
echo "编译时间戳: ${KBUILD_BUILD_TIMESTAMP:-编译时刻系统时间}"
echo "KSU分支版本: $KSU_TYPE"
echo "启用susfs: $APPLY_SUSFS"
echo "启用 KPM: $USE_PATCH_LINUX"
echo "应用 lz4&zstd 补丁: $APPLY_LZ4"
echo "应用网络功能增强优化配置: $APPLY_BETTERNET"
echo "应用 BBR 等算法: $APPLY_BBR"
echo "应用 Droidspaces 容器支持: $APPLY_DROIDSPACES"
echo "启用 Droidspaces 资源限制: $APPLY_DROIDSPACES_LIMITS"
echo "启用三星SSG IO调度器: $APPLY_SSG"
echo "启用Re-Kernel: $APPLY_REKERNEL"
echo "启用内核级基带保护: $APPLY_BBG"
echo "应用 Unicode Bypass Fix: $APPLY_UNICODE_BYPASS_FIX"
echo "应用杂项优化补丁: $APPLY_MISC_OPT"
echo "屏蔽调试模块: $BLOCK_DEBUG_MODULES"
echo "启用 ccache 缓存: $USE_CCACHE（目录 $CCACHE_DIR）"
echo "===================="
echo

# ===== 创建工作目录 =====
WORKDIR="$SCRIPT_DIR"
cd "$WORKDIR"

# Function to run a command with sudo if not already root
SU() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    else
        sudo "$@"
    fi
}

SKIP_DEPS=0

# clone_or_update <url> <dir> [branch] [clean_worktree]
# 每次调用都会查询远端：有更新则重新克隆；无更新或查询失败（离线）则复用本地克隆。
# clean_worktree=1 时，复用前先把上次构建打上的补丁作废（还原已跟踪文件 + 删除新增文件）。
clone_or_update() {
  local url="$1" dir="$2" branch="${3:-}" clean_worktree="${4:-0}"
  local remote_ref="HEAD" remote_sha="" local_sha=""

  [[ -n "$branch" ]] && remote_ref="refs/heads/$branch"

  if [[ -d "$dir/.git" ]]; then
    local_sha=$(git -C "$dir" rev-parse HEAD 2>/dev/null || echo "")
    if [[ -z "$local_sha" ]]; then
      echo ">>> $dir 不是有效 git 仓库，重新克隆"
      rm -rf "$dir"
    else
      # 20s 超时：网络不可达时按“无更新”处理，继续复用本地源码
      remote_sha=$(timeout 20 git ls-remote "$url" "$remote_ref" 2>/dev/null | awk 'NR==1{print $1}')
      if [[ -z "$remote_sha" ]]; then
        echo ">>> 无法查询 $url 的更新（网络不可用），复用现有 $dir"
      elif [[ "$remote_sha" == "$local_sha" ]]; then
        echo ">>> $dir 已是最新，复用现有克隆"
      else
        echo ">>> $dir 检测到远端更新，重新克隆"
        rm -rf "$dir"
      fi
    fi
  fi

  # 目录存在但不是有效 git 仓库（例如上次构建清掉了 .git）时先清理
  if [[ -e "$dir" && ! -d "$dir/.git" ]]; then
    rm -rf "$dir"
  fi

  if [[ -d "$dir/.git" ]]; then
    if [[ "$clean_worktree" == "1" ]]; then
      # 直接清空工作区（只保留 .git）再重新 checkout：
      # 打过的补丁、补丁新增的文件、out 构建目录（含 .version 版本计数）一并归零，
      # 每次都是全新的源码树与构建状态，uname 里的 #N 恒为 #1（代价是每次全量编译）。
      echo ">>> 正在清空 $dir 工作区（保留 .git）并重新 checkout（本次为全量编译）"
      find "$dir" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
      git -C "$dir" reset --hard -q
    fi
    return 0
  fi

  if [[ -n "$branch" ]]; then
    git clone --depth=1 -b "$branch" "$url" "$dir"
  else
    git clone --depth=1 "$url" "$dir"
  fi
}

# ===== 依赖检查（与源码更新检查完全解耦） =====
# 只有“依赖标记缺失”或“工具链实际不存在”时才安装依赖，检查源码更新不会触发重装。
HAS_VALID_DEPS=0
if [[ -f "$DEPS_MARKER" ]] && { command -v clang-20 >/dev/null 2>&1 || [[ -x /usr/lib/llvm-20/bin/clang ]]; }; then
  HAS_VALID_DEPS=1
fi

if [[ "${FORCE_INSTALL_DEPS:-n}" == [yY] ]]; then
  SKIP_DEPS=0
  echo ">>> FORCE_INSTALL_DEPS=y，强制重装依赖"
elif [[ "$HAS_VALID_DEPS" == "0" ]]; then
  SKIP_DEPS=0
  echo ">>> 未检测到可用的 llvm-20 工具链或依赖标记，将安装构建依赖"
else
  read -p "是否跳过依赖安装？(y/n，默认：y): " SKIP_ANS
  SKIP_ANS=${SKIP_ANS:-y}
  if [[ "$SKIP_ANS" == [yY] ]]; then
    SKIP_DEPS=1
  else
    SKIP_DEPS=0
  fi
fi

echo ">>> 源码策略：每次运行都检查远端更新；有更新则重新拉取，无更新或连不上则复用本地"

# ===== 安装构建依赖 =====
if [[ "$SKIP_DEPS" == "0" ]]; then
  echo ">>> 安装构建依赖..."
  # 部分环境 firefox 是 snap 安装，apt-mark hold 会报“无候选版本”，忽略即可
  for pkg in firefox libc-bin man-db; do
    SU apt-mark hold "$pkg" || echo ">>> 无法 hold $pkg，已跳过"
  done
  SU rm -rf /var/lib/man-db/auto-update
  SU apt-get update
  # rsync：BakaSU preinit_runner.mk 内部会调 headers_install，装上可避免 rsync 缺失的报错（不装也能编译）
  SU apt-get install --no-install-recommends -y curl bison flex clang binutils dwarves git lld ccache pahole zip perl make gcc python3 python-is-python3 bc libssl-dev libelf-dev cpio xz-utils tar unzip rsync
  rm -f ./llvm.sh
  wget https://apt.llvm.org/llvm.sh
  chmod +x llvm.sh
  SU ./llvm.sh 20 all
  touch "$DEPS_MARKER"
else
  echo ">>> 已跳过依赖安装"
fi

# ===== 初始化/复用仓库（有更新才重新 clone） =====
echo ">>> 初始化仓库..."
mkdir -p kernel_workspace
cd kernel_workspace

clone_or_update "$SRC_REPO" common "$SRC_BRANCH" 1

# ===== 克隆补丁仓库（统一补丁来源，避免逐个下载） =====
echo ">>> 初始化补丁仓库..."
clone_or_update https://github.com/cxygek/oppo_oplus_realme_sm8650.git patch_repo custom
PATCH_REPO="$WORKDIR/kernel_workspace/patch_repo"

# ===== 6.1.157 (SM8635) 源码树适配：补齐 OKI 树缺失的 vendor 目录与调度/KABI 修正 =====
# 该树缺少 vendor 目录（存在悬空软链接）、task_struct KABI 槽位错位、重复导出符号，
# 直接编译会失败或刷入后无限重启，故按 CI（fastbuild_6.1.157.yml）逐项修复。
echo ">>> 应用 6.1.157 源码树适配补丁..."
cd "$WORKDIR/kernel_workspace/common"

# 1. 移除 block/blk-mq.c 中多余导出的 test_task_ux 符号，避免与 vendor_boot 首阶段模块
#    oplus_bsp_sched_assist.ko 的导出符号/CRC 冲突导致开机无限重启
sed -i '/EXPORT_SYMBOL_GPL(test_task_ux);/d' block/blk-mq.c
if grep -q "EXPORT_SYMBOL_GPL(test_task_ux)" block/blk-mq.c; then
  echo ">>> 错误：未能移除 block/blk-mq.c 中的 EXPORT_SYMBOL_GPL(test_task_ux)！"
  exit 1
fi

# 2. 修复 task_struct KABI 槽位错位（CONFIG_SLIM_SCHED 把 dmabuf_info 从 slot 2 挤到 slot 4）
python3 -c 'p="include/linux/sched.h"; s=open(p,encoding="utf-8").read(); old="\tANDROID_KABI_USE(1, unsigned int saved_state);\n#ifdef CONFIG_SLIM_SCHED\n\tANDROID_KABI_USE(2, unsigned long sched_prop);\n\tANDROID_KABI_USE(3, struct sched_ext_entity *scx);\n\tANDROID_KABI_USE(4, struct task_dma_buf_info *dmabuf_info);\n#else\n\tANDROID_KABI_USE(2, struct task_dma_buf_info *dmabuf_info);\n\tANDROID_KABI_RESERVE(3);\n\tANDROID_KABI_RESERVE(4);\n#endif"; new="\tANDROID_KABI_USE(1, unsigned int saved_state);\n\tANDROID_KABI_USE(2, struct task_dma_buf_info *dmabuf_info);\n#ifdef CONFIG_SLIM_SCHED\n\tANDROID_KABI_USE(3, unsigned long sched_prop);\n\tANDROID_KABI_USE(4, struct sched_ext_entity *scx);\n#else\n\tANDROID_KABI_RESERVE(3);\n\tANDROID_KABI_RESERVE(4);\n#endif"; assert old in s, "sched.h KABI pattern not found!"; open(p,"w",encoding="utf-8").write(s.replace(old,new,1))'

# 3. 移除 6 个指向外部 vendor 目录的悬空软链接，打入 1c9edfd50d2a.patch（过滤其中的软链接删除块）
rm -rf drivers/soc/oplus/oplus_resctrl drivers/soc/oplus/storage kernel/locking/locking_main.h kernel/locking/oplus_locking.c kernel/locking/sa_common_struct.h kernel/oplus_cpu
fetch_patch() {
  curl -fsSL --retry 3 -m 120 "https://github.com/cctv18/android_kernel_common_oneplus_sm8650/commit/$1.patch" -o "$2"
}
fetch_patch 1c9edfd50d2a 1c9edfd50d2a.patch
python3 -c 'import re; p=open("1c9edfd50d2a.patch",encoding="utf-8").read(); p=re.sub(r"diff --git a/[^\n]+\ndeleted file mode 120000\n.*?(?=\ndiff --git |\Z)","",p,flags=re.S); open("1c9edfd50d2a.patch","w",encoding="utf-8").write(p)'
git apply -p1 1c9edfd50d2a.patch
rm -f 1c9edfd50d2a.patch

# 4. 同步 6.1.157 (SM8635) 最新更新的 7 个 oplus_cpu 文件
for rel in sched/sched_assist/sa_common.c sched/sched_assist/sa_common.h sched/sched_assist/sa_ddl.c sched/sched_assist/sa_fair.c sched/sched_assist/sa_oemdata.c sched/sched_assist/sched_assist.c waker_identify/waker_identify.c; do
  mkdir -p "kernel/oplus_cpu/$(dirname "$rel")"
  curl -fsSL --retry 3 -m 120 "$MODULES_RAW/vendor/oplus/kernel/cpu/$rel" -o "kernel/oplus_cpu/$rel"
done

# 5. 按需加入 brutal/SSG/Re-Kernel 支持（对应功能未开启时不打，保持源码干净）
if [[ "$APPLY_BBR" == [yYdD] ]]; then
  fetch_patch 8cd9786cbcc5 8cd9786cbcc5.patch
  patch -p1 -F 3 < 8cd9786cbcc5.patch
  rm -f 8cd9786cbcc5.patch
fi
if [[ "$APPLY_SSG" == [yY] ]]; then
  fetch_patch a7a67b52a514 a7a67b52a514.patch
  patch -p1 -F 3 < a7a67b52a514.patch
  rm -f a7a67b52a514.patch
fi
if [[ "$APPLY_REKERNEL" == [yY] ]]; then
  fetch_patch 81bd0078c430 81bd0078c430.patch
  patch -p1 -F 3 < 81bd0078c430.patch
  rm -f 81bd0078c430.patch
fi
cd "$WORKDIR/kernel_workspace"

# ===== 清除 abi 文件、去除 -dirty 后缀 =====
echo ">>> 正在清除 ABI 文件及去除 dirty 后缀..."
rm common/android/abi_gki_protected_exports_* || true

for f in common/scripts/setlocalversion; do
  sed -i 's/ -dirty//g' "$f"
  sed -i '$i res=$(echo "$res" | sed '\''s/-dirty//g'\'')' "$f"
done

# ===== 替换版本后缀 =====
echo ">>> 替换内核版本后缀..."
for f in ./common/scripts/setlocalversion; do
  sed -i "\$s|echo \"\\\$res\"|echo \"-${CUSTOM_SUFFIX}\"|" "$f"
done

# ===== 拉取 KSU 并设置版本号 =====
if [[ $KSU_BRANCH == [yYrR] ]]; then
  echo ">>> 拉取 BakaSU 并设置版本（由于SukiSU长期未维护无法正常编译，且BakaSU兼容sukisu管理器，故SukiSU源码仓库已重定向为bakasu）..."
  curl -LSs "https://raw.githubusercontent.com/Baka-SU/BakaSU/main/kernel/setup.sh" | bash -s main
  echo 'CONFIG_KSU_FULL_NAME_FORMAT="%TAG_NAME%-%COMMIT_SHA%@cctv18"' >> ./common/arch/arm64/configs/gki_defconfig
  cd ./KernelSU
  # 补齐 KSU_SUSFS_PRIORITY_UID_FILTER 支持（上游 main 尚未合入时由脚本注入）
  if ! grep -q "KSU_SUSFS_PRIORITY_UID_FILTER" kernel/Kconfig; then
    sed -i '/config KSU_SUSFS_SUS_MAP/i config KSU_SUSFS_PRIORITY_UID_FILTER\n    bool "Enable priority uid filter"\n    depends on KSU_SUSFS\n    default y\n' kernel/Kconfig
  fi
  if ! grep -q "CMD_SUSFS_SET_PRIORITY_UID_FILTER" kernel/supercall/dispatch.c; then
    sed -i '/case CMD_SUSFS_ENABLE_AVC_LOG_SPOOFING:/i #ifdef CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER\n    case CMD_SUSFS_SET_PRIORITY_UID_FILTER: {\n        susfs_set_priority_uid_filter(arg);\n        return 0;\n    }\n#endif' kernel/supercall/dispatch.c
  fi
  if ! grep -q "susfs_parse_priority_app_strings" kernel/manager/throne_tracker.c; then
    sed -i '/#include <linux\/kernel.h>/a #ifdef CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER\n#include <linux/susfs.h>\n#endif' kernel/manager/throne_tracker.c
    sed -i '/revert_creds(old_cred);/a #ifdef CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER\n    susfs_parse_priority_app_strings();\n#endif' kernel/manager/throne_tracker.c
  fi
  # preinit_runner.mk 直接调用 clang 解析头文件目录，避免 ccache/cc-wrapper 干扰
  if [ -f kernel/tools/code_generation/preinit_runner/preinit_runner.mk ]; then
    sed -i 's/\$(CC) -print-file-name=include/clang -print-file-name=include/g' kernel/tools/code_generation/preinit_runner/preinit_runner.mk
  fi
  cd "$WORKDIR/kernel_workspace"
elif [[ "$KSU_BRANCH" == "n" || "$KSU_BRANCH" == "N" ]]; then
  echo ">>> 拉取 KernelSU Next 并设置版本..."
  curl -LSs "https://raw.githubusercontent.com/pershoot/KernelSU-Next/refs/heads/dev-susfs/kernel/setup.sh" | bash -s dev-susfs
  cd KernelSU-Next
  rm -rf .git
  KSU_VERSION=$(expr $(curl -sI "https://api.github.com/repos/pershoot/KernelSU-Next/commits?sha=dev&per_page=1" | grep -i "link:" | sed -n 's/.*page=\([0-9]*\)>; rel="last".*/\1/p') "+" 30000)
  sed -i "s/KSU_VERSION_FALLBACK := 1/KSU_VERSION_FALLBACK := $KSU_VERSION/g" kernel/Kbuild
  KSU_GIT_TAG=$(curl -sL "https://api.github.com/repos/KernelSU-Next/KernelSU-Next/tags" | grep -o '"name": *"[^"]*"' | head -n 1 | sed 's/"name": "//;s/"//')
  sed -i "s/KSU_VERSION_TAG_FALLBACK := v0.0.1/KSU_VERSION_TAG_FALLBACK := $KSU_GIT_TAG/g" kernel/Kbuild
  #为KernelSU Next添加WildKSU管理器支持
  cd ../common/drivers/kernelsu
  cp "$PATCH_REPO/other_patch/apk_sign.patch" ./apk_sign.patch
  patch -p2 -N -F 3 < apk_sign.patch || true
  cd "$WORKDIR/kernel_workspace"
elif [[ "$KSU_BRANCH" == "k" || "$KSU_BRANCH" == "K" ]]; then
  echo ">>> 拉取 KernelSU (tiann/KernelSU) 并设置版本..."
  curl -LSs "https://raw.githubusercontent.com/tiann/KernelSU/refs/heads/main/kernel/setup.sh" | bash -s main
  cd ./KernelSU
  KSU_VERSION=$(expr $(curl -sI "https://api.github.com/repos/tiann/KernelSU/commits?sha=main&per_page=1" | grep -i "link:" | sed -n 's/.*page=\([0-9]*\)>; rel="last".*/\1/p') "+" 30000)
  sed -i "s/DKSU_VERSION=16/DKSU_VERSION=${KSU_VERSION}/" kernel/Kbuild
  cd "$WORKDIR/kernel_workspace"
else
  echo "已选择无内置KernelSU模式，跳过配置..."
fi

# ===== 克隆补丁仓库&应用 SUSFS 补丁 =====
cd "$WORKDIR/kernel_workspace"
echo ">>> 应用 SUSFS&hook 补丁..."
if [[ "$APPLY_SUSFS" == [yY] && "$KSU_BRANCH" != [lL] ]]; then
  echo ">>> 初始化 susfs4ksu 补丁仓库..."
  clone_or_update https://github.com/cctv18/susfs4oki.git susfs4ksu oki-android14-6.1
  # 6.1.157 树使用上游最新 fs/ 与 include/linux/ 覆盖 oki 分支的对应文件
  clone_or_update https://gitlab.com/simonpunk/susfs4ksu.git susfs4ksu_upstream gki-android14-6.1
  cp ./susfs4ksu_upstream/kernel_patches/fs/* ./susfs4ksu/kernel_patches/fs/
  cp ./susfs4ksu_upstream/kernel_patches/include/linux/* ./susfs4ksu/kernel_patches/include/linux/
  cp "$PATCH_REPO/other_patch/69_hide_stuff.patch" ./common/69_hide_stuff.patch
  cp ./susfs4ksu/kernel_patches/50_add_susfs_in_gki-android14-6.1.patch ./common/
  cp ./susfs4ksu/kernel_patches/fs/* ./common/fs/
  cp ./susfs4ksu/kernel_patches/include/linux/* ./common/include/linux/
  cd ./common
  # 6.1.157 在 fs/namespace.c 中新增了 #include <trace/hooks/blk.h>，需先临时移除以确保 SUSFS Hunk #1 完整打入
  sed -i '/#include <trace\/hooks\/blk.h>/d' fs/namespace.c
  patch -p1 -F 3 < 50_add_susfs_in_gki-android14-6.1.patch || true
  sed -i '/#include "internal.h"/a #include <trace/hooks/blk.h>' fs/namespace.c
  # 同步打入 block/ioprio.c 与 kernel/sys.c 的 priority_uid_filter 补丁块
  python3 -c 'import pathlib; p=pathlib.Path("block/ioprio.c"); s=p.read_text(); p.write_text(s.replace("SYSCALL_DEFINE3(ioprio_set,", "#ifdef CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER\nextern bool susfs_is_priority_uid_filtered(uid_t uid);\n#endif\n\nSYSCALL_DEFINE3(ioprio_set,", 1).replace("\t\t\tif (!who)\n\t\t\t\tuser = current_user();\n\t\t\telse\n\t\t\t\tuser = find_user(uid);", "\t\t\tif (!who)\n\t\t\t\tuser = current_user();\n\t\t\telse {\n#ifdef CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER\n\t\t\t\tif (current_uid().val >= 10000 && susfs_is_priority_uid_filtered(uid.val))\n\t\t\t\t\tbreak;\n#endif\n\t\t\t\tuser = find_user(uid);\n\t\t\t}", 2)) if "CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER" not in s else None; p2=pathlib.Path("kernel/sys.c"); s2=p2.read_text(); p2.write_text(s2.replace("SYSCALL_DEFINE3(setpriority,", "#ifdef CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER\nextern bool susfs_is_priority_uid_filtered(uid_t uid);\n#endif\n\nSYSCALL_DEFINE3(setpriority,", 1).replace("\t\tif (!who)\n\t\t\tuid = cred->uid;\n\t\telse if (!uid_eq(uid, cred->uid)) {\n\t\t\tuser = find_user(uid);", "\t\tif (!who)\n\t\t\tuid = cred->uid;\n\t\telse if (!uid_eq(uid, cred->uid)) {\n#ifdef CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER\n\t\t\tif (cred->uid.val >= 10000 && susfs_is_priority_uid_filtered(uid.val))\n\t\t\t\tgoto out_unlock;\n#endif\n\t\t\tuser = find_user(uid);", 2)) if "CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER" not in s2 else None'
  patch -p1 -N -F 3 < 69_hide_stuff.patch || true
  cd "$WORKDIR/kernel_workspace"
  if [[ "$KSU_BRANCH" == [kK] ]]; then
    cp ./susfs4ksu/kernel_patches/KernelSU/10_enable_susfs_for_ksu.patch ./KernelSU/
    cd ./KernelSU
    patch -p1 -F 3 < 10_enable_susfs_for_ksu.patch || true
    cd "$WORKDIR/kernel_workspace"
  fi
else
  echo ">>> 未开启susfs，跳过susfs补丁配置..."
fi

# ===== 应用 LZ4 & ZSTD 补丁 =====
if [[ "$APPLY_LZ4" == "y" || "$APPLY_LZ4" == "Y" ]]; then
  echo ">>> 正在添加lz4 1.11.1 & zstd 1.6.0补丁..."
  cp "$PATCH_REPO/zram_patch/001-lz4.patch" ./common/
  cp "$PATCH_REPO/zram_patch/002-zstd.patch" ./common/
  cd "$WORKDIR/kernel_workspace/common"
  git apply -p1 < 001-lz4.patch || true
  patch -p1 -F 3 < 002-zstd.patch || true
  cd "$WORKDIR/kernel_workspace"
else
  echo ">>> 跳过 LZ4&ZSTD 补丁..."
  cd "$WORKDIR/kernel_workspace"
fi

# ===== 屏蔽指定 vendor 模块 =====
if [[ "$BLOCK_DEBUG_MODULES" == [yY] ]]; then
  echo ">>> 正在应用 vendor 模块屏蔽补丁..."
  DEBLOAT_PATCH="$PATCH_REPO/other_patch/vendor_modules_blacklist_6.1.patch"
  if [[ ! -f "$DEBLOAT_PATCH" ]]; then
    echo ">>> 错误：未找到 $DEBLOAT_PATCH，请先同步 patch_repo"
    exit 1
  fi
  cd ./common
  cp "$DEBLOAT_PATCH" ./vendor_modules_blacklist_6.1.patch
  if ! patch -p1 -F 3 < vendor_modules_blacklist_6.1.patch; then
    echo ">>> 错误：vendor 模块屏蔽补丁应用失败，已中止编译"
    exit 1
  fi
  cd "$WORKDIR/kernel_workspace"
fi

# ===== 添加 defconfig 配置项 =====
echo ">>> 添加 defconfig 配置项..."
DEFCONFIG_FILE=./common/arch/arm64/configs/gki_defconfig

# 写入通用 SUSFS/KSU 配置
echo "CONFIG_KSU=y" >> "$DEFCONFIG_FILE"
if [[ "$APPLY_SUSFS" == [yY] ]]; then
  echo "CONFIG_KSU_SUSFS=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_HAS_MAGIC_MOUNT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_SUS_PATH=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_SUS_MOUNT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_AUTO_ADD_SUS_KSU_DEFAULT_MOUNT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_AUTO_ADD_SUS_BIND_MOUNT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_SUS_KSTAT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_TRY_UMOUNT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_AUTO_ADD_TRY_UMOUNT_FOR_BIND_MOUNT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_SPOOF_UNAME=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_ENABLE_LOG=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_OPEN_REDIRECT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_SUS_MAP=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER=y" >> "$DEFCONFIG_FILE"
else
  echo "CONFIG_KSU_SUSFS=n" >> "$DEFCONFIG_FILE"
fi
#添加对 Mountify (backslashxx/mountify) 模块的支持
echo "CONFIG_TMPFS_XATTR=y" >> "$DEFCONFIG_FILE"
echo "CONFIG_TMPFS_POSIX_ACL=y" >> "$DEFCONFIG_FILE"

# 开启O2编译优化配置
echo "CONFIG_CC_OPTIMIZE_FOR_PERFORMANCE=y" >> "$DEFCONFIG_FILE"
#跳过将uapi标准头安装到 usr/include 目录的不必要操作，节省编译时间
#（BakaSU 的 preinit_runner.mk 会自行按需安装 UAPI 头，不依赖这个配置项）
echo "CONFIG_HEADERS_INSTALL=n" >> "$DEFCONFIG_FILE"

# 屏蔽指定 vendor 模块（配合 vendor_modules_blacklist_6.1.patch）
if [[ "$BLOCK_DEBUG_MODULES" == [yY] ]]; then
  echo "CONFIG_DEBLOAT_VENDOR_MODULES=\"$DEBLOAT_MODULES\"" >> "$DEFCONFIG_FILE"
fi

# 应用 CVE_2026_43499 修复补丁（6.1.157 上游已内置该修复，-N 避免重复打补丁报错）
cd common
cp "$PATCH_REPO/other_patch/cve-2026-43499-rtmutex-6.1.patch" ./cve-2026-43499-rtmutex-6.1.patch
patch -p1 -N -F 3 < cve-2026-43499-rtmutex-6.1.patch || true
cd ..

# ===== 应用 Unicode Bypass Fix 补丁 =====
if [[ "$APPLY_UNICODE_BYPASS_FIX" == [yY] ]]; then
  echo ">>> 正在应用 Unicode Bypass Fix 补丁..."
  cd ./common
  cp "$PATCH_REPO/other_patch/unicode_bypass_fix.patch" ./unicode_bypass_fix.patch
  patch -p1 -F 3 < unicode_bypass_fix.patch || true
  cd ..
fi

# ===== 应用杂项优化补丁 =====
if [[ "$APPLY_MISC_OPT" == [yY] ]]; then
  echo ">>> 正在应用杂项优化补丁..."
  cd ./common
  PATCHES=(
    file_struct_8bytes_align.patch
    mem_opt_prefetch.patch
    optimise_memcmp.patch
    adjust_cpu_scan_order.patch
    minimise_wakeup_time.patch
    avoid_extra_s2idle_wake_attempts.patch
    reduce_cache_pressure.patch
    disable_cache_hot_buddy.patch
    increase_sk_mem_packets.patch
    f2fs_reduce_congestion.patch
    f2fs_enlarge_min_fsync_blocks.patch
    reduce_gc_thread_sleep_time.patch
    int_sqrt.patch
    clear_page_16bytes_align.patch
    reduce_freeze_timeout.patch
    hide_adb_jdwp_sockets.patch
  )
  for p in "${PATCHES[@]}"; do
    echo ">>> 应用杂项优化补丁: $p"
    cp "$PATCH_REPO/other_patch/$p" ./"$p" || exit 1
    patch -p1 -F 3 < "$p" || echo "警告: $p 应用失败，已跳过"
  done
  cd ..
fi

# ===== 保住 af_unix 关键函数符号（vendor 模块要在这几个函数上挂 kprobe）=====
# SUSFS 把 .bind/.connect 换成 susfs_* 包装后，原函数只剩一个调用者会被编译器内联，
# unix_bind/unix_dgram_connect/unix_stream_connect 三个符号从内核消失，
# 导致 oplus_network_linkpower_module 的 kretprobe(unix_stream_connect) 注册失败、模块 init 失败。
if [[ "$APPLY_SUSFS" == [yY] && -f ./common/net/unix/af_unix.c ]]; then
  for fn in unix_bind unix_dgram_connect unix_stream_connect; do
    sed -i "s/^static int $fn(struct socket \*sock/static noinline int $fn(struct socket *sock/" ./common/net/unix/af_unix.c
  done
  if [[ "$(grep -c '^static noinline int unix_' ./common/net/unix/af_unix.c)" != "3" ]]; then
    echo ">>> 警告：af_unix 符号保护未全部生效（susfs 补丁的函数签名可能变化）"
  fi
fi

# ===== 启用网络功能增强优化配置 =====
if [[ "$APPLY_BETTERNET" == "y" || "$APPLY_BETTERNET" == "Y" ]]; then
  echo ">>> 正在启用网络功能增强优化配置..."
  echo "CONFIG_BPF_STREAM_PARSER=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_NETFILTER_XT_MATCH_ADDRTYPE=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_NETFILTER_XT_SET=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_MAX=65534" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_BITMAP_IP=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_BITMAP_IPMAC=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_BITMAP_PORT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_IP=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_IPMARK=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_IPPORT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_IPPORTIP=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_IPPORTNET=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_IPMAC=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_MAC=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_NETPORTNET=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_NET=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_NETNET=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_NETPORT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_HASH_NETIFACE=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP_SET_LIST_SET=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP6_NF_NAT=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IP6_NF_TARGET_MASQUERADE=y" >> "$DEFCONFIG_FILE"
  #由于部分机型的vintf兼容性检测规则，在开启CONFIG_IP6_NF_NAT后开机会出现"您的设备内部出现了问题。请联系您的设备制造商了解详情。"的提示，故添加一个配置修复补丁，在编译内核时隐藏CONFIG_IP6_NF_NAT=y但不影响对应功能编译
  cd common
  cp "$PATCH_REPO/other_patch/config.patch" ./config.patch
  patch -p1 -F 3 < config.patch || true
  cd ..
fi

# ===== 添加 BBR 等一系列拥塞控制算法 =====
if [[ "$APPLY_BBR" == "y" || "$APPLY_BBR" == "Y" || "$APPLY_BBR" == "d" || "$APPLY_BBR" == "D" ]]; then
  echo ">>> 正在添加 BBR 等一系列拥塞控制算法..."
  echo "CONFIG_TCP_CONG_ADVANCED=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_TCP_CONG_BBR=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_TCP_CONG_CUBIC=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_TCP_CONG_VEGAS=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_TCP_CONG_NV=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_TCP_CONG_WESTWOOD=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_TCP_CONG_HTCP=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_TCP_CONG_BRUTAL=y" >> "$DEFCONFIG_FILE"
  if [[ "$APPLY_BBR" == "d" || "$APPLY_BBR" == "D" ]]; then
    echo "CONFIG_DEFAULT_TCP_CONG=bbr" >> "$DEFCONFIG_FILE"
  else
    echo "CONFIG_DEFAULT_TCP_CONG=cubic" >> "$DEFCONFIG_FILE"
  fi
fi

# ===== 启用 Droidspaces 容器支持 =====
if [[ "$APPLY_DROIDSPACES" == [sSeE] ]]; then
  echo ">>> 正在添加 Droidspaces 容器支持..."
  # 开启 Droidspaces 容器所需内核支持
  echo "CONFIG_PID_NS=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_IPC_NS=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_USER_NS=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_SYSVIPC=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_DEVTMPFS=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_NAMESPACES=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_POSIX_MQUEUE=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_NETFILTER_XT_MATCH_ADDRTYPE=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_NETFILTER_XT_TARGET_LOG=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_NETFILTER_XT_MATCH_RECENT=y" >> "$DEFCONFIG_FILE"
  # 开启 NTSync
  echo "CONFIG_NTSYNC=y" >> "$DEFCONFIG_FILE"
  cd common
  # 应用 Droidspaces 容器必须补丁
  cp "$PATCH_REPO/droidspaces_patch/fix_sysvipc_kabi_6_7_8.patch" ./fix_sysvipc_kabi_6_7_8.patch
  patch -p1 -F 3 < fix_sysvipc_kabi_6_7_8.patch || true
  # 修补 oplus_bsp_midas 行为，避免开机崩溃
  cp "$PATCH_REPO/droidspaces_patch/fix_oplus_bsp_midas.patch" ./fix_oplus_bsp_midas.patch
  patch -p1 -F 3 < fix_oplus_bsp_midas.patch || true
  # 应用 NTSync 补丁
  cp "$PATCH_REPO/droidspaces_patch/ntsync_base.patch" ./ntsync_base.patch
  cp "$PATCH_REPO/droidspaces_patch/ntsync_compat_android14-6.1.patch" ./ntsync_compat_android14-6.1.patch
  patch -p1 -F 3 < ntsync_base.patch || true
  patch -p1 -F 3 < ntsync_compat_android14-6.1.patch || true
  cd ..
  if [[ "$APPLY_DROIDSPACES" == [eE] ]]; then
    echo "正在启用容器环境扩展支持..."
    # 开启虚拟 HCI 设备支持
    echo "CONFIG_BT_HCIVHCI=y" >> "$DEFCONFIG_FILE"
    # 开启 systemd-coredump 支持
    echo "CONFIG_STATIC_USERMODEHELPER=n" >> "$DEFCONFIG_FILE"
    # 添加 Lindroid EVDI DRM 驱动
    echo "CONFIG_DRM_LINDROID_EVDI=y" >> "$DEFCONFIG_FILE"
    cd common
    cp "$PATCH_REPO/droidspaces_patch/evdi_drm.patch" ./evdi_drm.patch
    patch -p1 -F 3 < evdi_drm.patch || true
    cd ..
  fi
fi

# ===== 启用 Droidspaces 资源限制 =====
if [[ "$APPLY_DROIDSPACES_LIMITS" == [yY] ]]; then
  echo ">>> 正在启用 Droidspaces 资源限制（补丁基于 6.1.141，6.1.157 上未经验证）..."
  echo "CONFIG_CFS_BANDWIDTH=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_CGROUP_PIDS=y" >> "$DEFCONFIG_FILE"
  cd ./common
  # 修复 Cgroup SubSystem 破坏 kabi 导致的 bootloop
  cp "$PATCH_REPO/droidspaces_patch/fix_cgroup_limits_kabi_6.1.141.patch" ./fix_cgroup_limits_kabi_6.1.141.patch
  patch -p1 -F 3 < fix_cgroup_limits_kabi_6.1.141.patch || true
  cd ..
fi

# ===== 启用三星SSG IO调度器 =====
if [[ "$APPLY_SSG" == "y" || "$APPLY_SSG" == "Y" ]]; then
  echo ">>> 正在启用三星SSG IO调度器..."
  echo "CONFIG_MQ_IOSCHED_SSG=y" >> "$DEFCONFIG_FILE"
  echo "CONFIG_MQ_IOSCHED_SSG_CGROUP=y" >> "$DEFCONFIG_FILE"
fi

# ===== 启用Re-Kernel =====
if [[ "$APPLY_REKERNEL" == "y" || "$APPLY_REKERNEL" == "Y" ]]; then
  echo ">>> 正在启用Re-Kernel..."
  echo "CONFIG_REKERNEL=y" >> "$DEFCONFIG_FILE"
fi

# ===== 启用内核级基带保护 =====
if [[ "$APPLY_BBG" == "y" || "$APPLY_BBG" == "Y" ]]; then
  echo ">>> 正在启用内核级基带保护..."
  echo "CONFIG_BBG=y" >> "$DEFCONFIG_FILE"
  cd ./common
  curl -sSL https://github.com/cctv18/Baseband-guard/raw/master/setup.sh | bash
  sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' security/Kconfig
  cd ..
fi

# ===== 禁用 defconfig 检查 =====
echo ">>> 禁用 defconfig 检查..."
sed -i 's/check_defconfig//' ./common/build.config.gki

# ===== 编译内核 =====
echo ">>> 开始编译内核..."
cd common

BUILD_LOG="$WORKDIR/kernel_workspace/build.log"
STEP_EST="$WORKDIR/kernel_workspace/.build_step_estimate"
TOTAL_STEPS=$(cat "$STEP_EST" 2>/dev/null || echo 0)
[[ "$TOTAL_STEPS" =~ ^[0-9]+$ ]] || TOTAL_STEPS=0
if [[ "$TOTAL_STEPS" -gt 0 ]]; then
  echo ">>> 参考上次编译：约 $TOTAL_STEPS 个编译步骤"
else
  echo ">>> 首次编译：按步骤计数，完成后记录总数供下次显示百分比"
fi

if [[ "$USE_CCACHE" == [yY] ]]; then
  if ! command -v ccache >/dev/null 2>&1; then
    echo ">>> 未找到 ccache，正在安装..."
    SU apt-get install --no-install-recommends -y ccache
  fi
  CC_BIN="ccache clang"
  HOSTCC_BIN="ccache clang"
  echo ">>> ccache 已启用，缓存目录: $CCACHE_DIR"
else
  CC_BIN="clang"
  HOSTCC_BIN="clang"
fi

echo ">>> 编译输出写入 $BUILD_LOG（终端仅显示进度；VERBOSE_BUILD=y 可实时输出）"
make -j$(nproc --all) LLVM=-20 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_ARM32=arm-linux-gnuabeihf- CC="$CC_BIN" LD=ld.lld HOSTCC="$HOSTCC_BIN" HOSTLD=ld.lld O=out KCFLAGS+=-O2 KCFLAGS+=-Wno-error gki_defconfig 2>&1 | tee "$BUILD_LOG"

# 说明：BakaSU 的 preinit_runner.mk 在 out/usr/include/linux/unistd.h 缺失时会自行调用
#       headers_install 生成 UAPI 头，本脚本无需（也不应该）额外预装一次。
make -j$(nproc --all) LLVM=-20 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_ARM32=arm-linux-gnuabeihf- CC="$CC_BIN" LD=ld.lld HOSTCC="$HOSTCC_BIN" HOSTLD=ld.lld O=out KCFLAGS+=-O2 KCFLAGS+=-Wno-error all 2>&1 | tee -a "$BUILD_LOG" | awk -v total="$TOTAL_STEPS" -v tmp="$STEP_EST.tmp" -v verbose="${VERBOSE_BUILD:-n}" '
  /^[[:space:]]+[A-Z][A-Z0-9_]*[[:space:]]+/ { step++ }
  {
    if (verbose == "y" || verbose == "Y") print
    if (step > 0 && (step == 1 || step % 20 == 0)) {
      if (total > 0) {
        pct = int(step * 100 / total)
        if (pct > 100) pct = 100
        bar = ""
        for (i = 0; i < 20; i++) bar = bar (i < pct / 5 ? "#" : ".")
        printf "\r\033[K>>> 编译进度 [%s] %d%% (%d/%d)", bar, pct, step, total
      } else {
        printf "\r\033[K>>> 编译进度: 已完成 %d 个步骤", step
      }
      fflush()
    }
  }
  END {
    print step + 0 > tmp
    printf "\n"
  }
'
build_rc=${PIPESTATUS[0]}
if [[ "$build_rc" -ne 0 ]]; then
  rm -f "$STEP_EST.tmp"
  echo ">>> 内核编译失败！最后 60 行日志："
  tail -n 60 "$BUILD_LOG"
  echo ">>> 完整日志: $BUILD_LOG"
  exit 1
fi
mv "$STEP_EST.tmp" "$STEP_EST"
echo ">>> 内核编译成功！"
if [[ "$USE_CCACHE" == [yY] ]]; then
  echo ">>> ccache 统计："
  ccache -s | head -12
fi

# ===== 选择使用 patch_linux (KPM补丁)=====
OUT_DIR="$WORKDIR/kernel_workspace/common/out/arch/arm64/boot"
if [[ "$USE_PATCH_LINUX" == [yY] ]]; then
  echo ">>> 使用 kptools-linux 工具处理输出..."
  cd "$OUT_DIR"
  wget https://github.com/KernelSU-Next/KPatch-Next/releases/latest/download/kptools-linux
  wget https://github.com/KernelSU-Next/KPatch-Next/releases/latest/download/kpimg-linux
  chmod +x ./kptools-linux
  ./kptools-linux -p -i ./Image -k ./kpimg-linux -o ./oImage
  rm -f Image
  mv oImage Image
  echo ">>> 已成功打上KP-N补丁!"
  cd "$WORKDIR/kernel_workspace"
fi

# ===== 克隆并打包 AnyKernel3 =====
cd "$WORKDIR/kernel_workspace"
echo ">>> 初始化 AnyKernel3 项目..."
clone_or_update https://github.com/cctv18/AnyKernel3 AnyKernel3
# 保留 .git 以便后续复用；zip -r ./* 不会打包隐藏目录

echo ">>> 拷贝内核镜像到 AnyKernel3 目录..."
cp "$OUT_DIR/Image" ./AnyKernel3/

echo ">>> 进入 AnyKernel3 目录并打包 zip..."
cd "$WORKDIR/kernel_workspace/AnyKernel3"

if [[ "$USE_PATCH_LINUX" == [yY] ]]; then
  wget https://github.com/cctv18/KPatch-Next/releases/latest/download/kpn.zip
fi

# ===== 生成 ZIP 文件名 =====
ZIP_NAME="Anykernel3-${MANIFEST}"

if [[ "$APPLY_SUSFS" == "y" || "$APPLY_SUSFS" == "Y" ]]; then
  ZIP_NAME="${ZIP_NAME}-susfs"
fi
if [[ "$APPLY_LZ4" == "y" || "$APPLY_LZ4" == "Y" ]]; then
  ZIP_NAME="${ZIP_NAME}-lz4-zstd"
fi
if [[ "$USE_PATCH_LINUX" == [yY] ]]; then
  ZIP_NAME="${ZIP_NAME}-kpm"
fi
if [[ "$APPLY_BBR" == "y" || "$APPLY_BBR" == "Y" ]]; then
  ZIP_NAME="${ZIP_NAME}-bbr"
fi
if [[ "$APPLY_DROIDSPACES" == [sSeE] ]]; then
  ZIP_NAME="${ZIP_NAME}-dss"
fi
if [[ "$APPLY_DROIDSPACES_LIMITS" == [yY] ]]; then
  ZIP_NAME="${ZIP_NAME}-dslimits"
fi
if [[ "$APPLY_SSG" == "y" || "$APPLY_SSG" == "Y" ]]; then
  ZIP_NAME="${ZIP_NAME}-ssg"
fi
if [[ "$APPLY_REKERNEL" == "y" || "$APPLY_REKERNEL" == "Y" ]]; then
  ZIP_NAME="${ZIP_NAME}-rek"
fi
if [[ "$APPLY_BBG" == "y" || "$APPLY_BBG" == "Y" ]]; then
  ZIP_NAME="${ZIP_NAME}-bbg"
fi
if [[ "$APPLY_UNICODE_BYPASS_FIX" == "y" || "$APPLY_UNICODE_BYPASS_FIX" == "Y" ]]; then
  ZIP_NAME="${ZIP_NAME}-unicodefix"
fi
if [[ "$APPLY_MISC_OPT" == "y" || "$APPLY_MISC_OPT" == "Y" ]]; then
  ZIP_NAME="${ZIP_NAME}-miscopt"
fi
if [[ "$BLOCK_DEBUG_MODULES" == [yY] ]]; then
  ZIP_NAME="${ZIP_NAME}-debloat"
fi

ZIP_NAME="${ZIP_NAME}-v$(date +%Y%m%d).zip"

# ===== 打包 ZIP 文件 =====
echo ">>> 打包文件: $ZIP_NAME"
zip -r "../$ZIP_NAME" ./*

ZIP_PATH="$(realpath "../$ZIP_NAME")"
echo ">>> 打包完成 文件所在目录: $ZIP_PATH"
