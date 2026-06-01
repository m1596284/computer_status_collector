#!/usr/bin/env bash
# collect_specs.sh — 收集電腦規格，輸出 {hostname}.txt
# 支援：macOS (Apple Silicon / Intel) + Linux (Ubuntu / Debian)
# 用途：判斷哪台電腦最適合長時間跑 Stage 1 Local LLM 任務

HOSTNAME_STR=$(hostname -s 2>/dev/null || hostname)
OUTPUT_FILE="${HOSTNAME_STR}.txt"
OS_TYPE="$(uname -s)"
ARCH="$(uname -m)"

kv() { printf "  %-22s %s\n" "$1:" "$2"; }
h()  { echo ""; echo "## $*"; echo ""; }

collect() {
  echo "========================================"
  echo "  電腦規格報告 — $(date '+%Y-%m-%d %H:%M:%S')"
  echo "  主機名稱: $HOSTNAME_STR"
  echo "  架構:     $ARCH"
  echo "========================================"

  # ── 作業系統 ──────────────────────────────
  h "作業系統"
  if [[ "$OS_TYPE" == "Darwin" ]]; then
    kv "OS"      "$(sw_vers -productName 2>/dev/null) $(sw_vers -productVersion 2>/dev/null)"
    kv "Build"   "$(sw_vers -buildVersion 2>/dev/null)"
  else
    kv "OS"      "$(grep 'PRETTY_NAME' /etc/os-release 2>/dev/null | cut -d= -f2 | tr -d '"' || uname -s)"
    kv "Kernel"  "$(uname -r)"
  fi

  # ── CPU ───────────────────────────────────
  h "CPU"
  if [[ "$OS_TYPE" == "Darwin" ]]; then
    # Apple Silicon: machdep.cpu.brand_string 不存在，改用 hw.model 或 SPHardwareDataType
    if [[ "$ARCH" == "arm64" ]]; then
      CPU_MODEL=$(system_profiler SPHardwareDataType 2>/dev/null | grep "Chip:" | cut -d: -f2 | xargs)
      [[ -z "$CPU_MODEL" ]] && CPU_MODEL="Apple Silicon (arm64)"
      kv "型號"     "$CPU_MODEL"
      echo "  ⭐ Apple Silicon — GPU/CPU 共享統一記憶體，跑 LLM 效率極高"
    else
      kv "型號"     "$(sysctl -n machdep.cpu.brand_string 2>/dev/null)"
    fi
    kv "物理核心"   "$(sysctl -n hw.physicalcpu 2>/dev/null)"
    kv "邏輯核心"   "$(sysctl -n hw.logicalcpu 2>/dev/null)"
  else
    kv "型號"     "$(grep 'model name' /proc/cpuinfo 2>/dev/null | head -1 | cut -d: -f2 | xargs)"
    CORES_PER_SOC=$(lscpu 2>/dev/null | grep '^Core(s) per socket' | awk '{print $NF}')
    SOCKETS=$(lscpu 2>/dev/null | grep '^Socket(s)' | awk '{print $NF}')
    kv "物理核心"   "$((${CORES_PER_SOC:-0} * ${SOCKETS:-1}))"
    kv "邏輯核心"   "$(nproc 2>/dev/null)"
    kv "最大頻率"   "$(lscpu 2>/dev/null | grep 'CPU max MHz' | awk '{printf "%.2f GHz", $NF/1000}')"
  fi

  # ── 記憶體 ────────────────────────────────
  h "記憶體 (RAM)"
  if [[ "$OS_TYPE" == "Darwin" ]]; then
    TOTAL_BYTES=$(sysctl -n hw.memsize 2>/dev/null)
    kv "總容量"   "$(awk "BEGIN{printf \"%.0f GB\", ${TOTAL_BYTES:-0}/1073741824}")"
    MEM_TYPE=$(system_profiler SPHardwareDataType 2>/dev/null | grep "Memory:" | head -1 | cut -d: -f2 | xargs)
    [[ -n "$MEM_TYPE" ]] && kv "型別" "$MEM_TYPE"
    if [[ "$ARCH" == "arm64" ]]; then
      echo "  ⭐ 統一記憶體 → LLM 可使用全部 RAM 當 VRAM"
    fi
  else
    kv "總容量"   "$(awk '/MemTotal/    {printf "%.1f GB", $2/1048576}' /proc/meminfo 2>/dev/null)"
    kv "可用"     "$(awk '/MemAvailable/{printf "%.1f GB", $2/1048576}' /proc/meminfo 2>/dev/null)"
    kv "Swap"     "$(awk '/SwapTotal/   {printf "%.1f GB", $2/1048576}' /proc/meminfo 2>/dev/null)"
  fi

  # ── GPU ───────────────────────────────────
  h "顯示卡 (GPU / VRAM)"
  if [[ "$OS_TYPE" == "Darwin" ]]; then
    GPU_INFO=$(system_profiler SPDisplaysDataType 2>/dev/null \
      | grep -E "Chipset Model:|VRAM \(Total\)|VRAM \(Dynamic, Max\)|Metal:" \
      | sed 's/^[[:space:]]*/  /')
    if [[ -n "$GPU_INFO" ]]; then
      echo "$GPU_INFO"
    else
      echo "  (無法取得 GPU 資訊)"
    fi
    [[ "$ARCH" == "arm64" ]] && echo "  → Apple Silicon GPU 無獨立 VRAM，共享統一記憶體"
  else
    # NVIDIA
    if command -v nvidia-smi &>/dev/null; then
      echo "  [NVIDIA]"
      nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader 2>/dev/null \
        | while IFS=',' read -r gpu_name gpu_mem gpu_drv; do
            gpu_name=$(echo "$gpu_name" | xargs)
            gpu_mem=$(echo "$gpu_mem" | xargs | sed 's/ MiB//')
            gpu_drv=$(echo "$gpu_drv" | xargs)
            kv "  名稱"   "$gpu_name"
            kv "  VRAM"   "${gpu_mem} MiB ($(awk "BEGIN{printf \"%.1f GB\", ${gpu_mem}/1024}"))"
            kv "  Driver" "$gpu_drv"
          done
      CUDA_VER=$(nvidia-smi 2>/dev/null | grep -oE 'CUDA Version: [0-9.]+' | awk '{print $NF}')
      kv "  CUDA"    "${CUDA_VER:-N/A}"
    else
      echo "  無 NVIDIA GPU 或未安裝驅動"
    fi

    # AMD ROCm
    if command -v rocm-smi &>/dev/null; then
      echo ""
      echo "  [AMD ROCm]"
      rocm-smi --showmeminfo vram 2>/dev/null | head -6 | sed 's/^/    /' || true
    fi

    # lspci fallback
    echo ""
    echo "  [lspci GPU 清單]"
    lspci 2>/dev/null | grep -iE "vga|3d controller|display" | sed 's/^/    /' \
      || echo "    (lspci 不可用)"
  fi

  # ── 儲存空間 ──────────────────────────────
  h "儲存空間"
  df -h / 2>/dev/null | awk 'NR==2{printf "  根目錄 /：總量=%-8s 已用=%-8s 可用=%s\n", $2, $3, $4}'
  if [[ "$OS_TYPE" == "Darwin" ]]; then
    df -h "$HOME" 2>/dev/null | awk 'NR==2{printf "  Home：   總量=%-8s 已用=%-8s 可用=%s\n", $2, $3, $4}' || true
  fi

  # ── Ollama ────────────────────────────────
  h "Ollama (Local LLM runner)"
  if command -v ollama &>/dev/null; then
    kv "版本"   "$(ollama --version 2>/dev/null)"
    echo "  已下載模型:"
    ollama list 2>/dev/null | sed 's/^/    /' || echo "    (無法列出)"
  else
    echo "  未安裝"
    echo "  安裝指令: curl -fsSL https://ollama.com/install.sh | sh"
  fi

  # ── Python ────────────────────────────────
  h "Python 環境"
  kv "Python3"  "$(python3 --version 2>/dev/null || echo '未安裝')"
  kv "路徑"     "$(which python3 2>/dev/null || echo 'N/A')"
  command -v pip3    &>/dev/null && kv "pip3"   "$(pip3 --version 2>/dev/null | awk '{print $1,$2}')"
  command -v poetry  &>/dev/null && kv "Poetry" "$(poetry --version 2>/dev/null)"

  # ── Docker ────────────────────────────────
  h "Docker"
  if command -v docker &>/dev/null; then
    kv "版本"   "$(docker --version 2>/dev/null | cut -d, -f1)"
    if docker info &>/dev/null 2>&1; then
      kv "狀態"   "Running"
      docker info 2>/dev/null \
        | grep -E "Total Memory|CPUs|Operating System" \
        | sed 's/^[[:space:]]*/  /' || true
    else
      kv "狀態"   "已安裝，daemon 未啟動或無權限"
    fi
  else
    echo "  未安裝"
  fi

  # ── Node.js ───────────────────────────────
  h "Node.js"
  kv "Node"  "$(node --version 2>/dev/null || echo '未安裝')"
  kv "npm"   "$(npm --version 2>/dev/null || echo '未安裝')"

  # ── 網路連線 ──────────────────────────────
  h "網路連線測試"
  for url in \
    "https://api.anthropic.com" \
    "https://api.openai.com" \
    "https://huggingface.co" \
    "https://ollama.com"; do
    STATUS=$(curl -sSL --max-time 8 "$url" -o /dev/null -w "%{http_code}" 2>/dev/null || echo "CONN_FAIL")
    printf "  %-42s → HTTP %s\n" "$url" "$STATUS"
  done

  echo ""
  echo "========================================"
  echo "  報告結束"
  echo "========================================"
}

echo "收集電腦規格中..."
collect > "$OUTPUT_FILE" 2>&1
echo "完成！已寫入 $OUTPUT_FILE"
echo ""
cat "$OUTPUT_FILE"
