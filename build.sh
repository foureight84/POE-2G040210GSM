#!/usr/bin/env bash
set -euo pipefail

# Automated RTLPlayground + RTL8238B PoE firmware builder for MokerLink POE-2G040210GSM (2M-PCB49-V1.1).
# Does NOT contain or redistribute any proprietary Realtek/MokerLink firmware. Users supply their own
# official OEM firmware .bin OR a 2 MiB CH341A stock flash dump.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INPUT=""
IP_CFG="dhcp"
GW_CFG=""
NETMASK_CFG=""
PASSWORD="admin"
BUDGET_W=65
OUT_DIR="${SCRIPT_DIR}/output"
WORK_DIR="${SCRIPT_DIR}/work"
SKIP_DOCKER_BUILD=0

usage() {
  cat <<'EOF'
Usage: ./build.sh --input <oem_firmware.bin | stock_dump_2mib.bin> [options]

Options:
  --input <path>        Path to official OEM firmware (.bin) or 2 MiB stock SPI flash dump
  --ip <dhcp|IPv4>      Initial management IP mode (default: dhcp)
  --gw <IPv4>           Gateway (only used when --ip is static IPv4)
  --netmask <IPv4>      Netmask (default: 255.255.255.0 when --ip is static IPv4)
  --password <pass>     Initial web UI password (default: admin; 1-20 bytes, no newlines)
  --budget <watts>      PoE power budget shown in UI (default: 65, range 1-255)
  --out <dir>           Output directory (default: ./output)
  --work <dir>          Working clone directory (default: ./work)
  --skip-docker-build   Reuse existing rtlplayground-dev Docker image
  -h, --help            Show this help
EOF
}

require_arg() {
  if [[ $# -lt 2 ]]; then
    echo "Error: $1 requires a value." >&2
    usage
    exit 1
  fi
}

valid_ipv4() {
  python3 -c 'import ipaddress, sys; ipaddress.IPv4Address(sys.argv[1])' "$1" >/dev/null 2>&1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --input) require_arg "$@"; INPUT="$2"; shift 2 ;;
    --ip) require_arg "$@"; IP_CFG="$2"; shift 2 ;;
    --gw) require_arg "$@"; GW_CFG="$2"; shift 2 ;;
    --netmask) require_arg "$@"; NETMASK_CFG="$2"; shift 2 ;;
    --password) require_arg "$@"; PASSWORD="$2"; shift 2 ;;
    --budget) require_arg "$@"; BUDGET_W="$2"; shift 2 ;;
    --out) require_arg "$@"; OUT_DIR="$2"; shift 2 ;;
    --work) require_arg "$@"; WORK_DIR="$2"; shift 2 ;;
    --skip-docker-build) SKIP_DOCKER_BUILD=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

if [[ -z "${INPUT}" ]]; then
  echo "Error: --input is required." >&2
  usage
  exit 1
fi
if [[ ! -f "${INPUT}" ]]; then
  echo "Error: input file not found: ${INPUT}" >&2
  exit 1
fi

for cmd in git docker python3; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "Error: required tool not found: ${cmd}" >&2
    exit 1
  fi
done

if ! [[ "${BUDGET_W}" =~ ^[0-9]+$ ]] || (( 10#${BUDGET_W} < 1 || 10#${BUDGET_W} > 255 )); then
  echo "Error: --budget must be an integer 1..255" >&2
  exit 1
fi
BUDGET_W=$(( 10#${BUDGET_W} ))

if [[ -z "${PASSWORD}" ]] || [[ "${PASSWORD}" == *$'\n'* ]] || [[ "${PASSWORD}" == *$'\r'* ]]; then
  echo "Error: --password must be non-empty and must not contain newlines." >&2
  exit 1
fi
PW_BYTES=$(LC_ALL=C printf '%s' "${PASSWORD}" | wc -c | tr -d ' ')
if (( PW_BYTES > 20 )); then
  echo "Error: --password must be at most 20 bytes (firmware truncates longer passwords)." >&2
  exit 1
fi

if [[ "${IP_CFG}" != "dhcp" ]]; then
  if ! valid_ipv4 "${IP_CFG}"; then
    echo "Error: --ip must be 'dhcp' or a valid IPv4 address: ${IP_CFG}" >&2
    exit 1
  fi
  if [[ -n "${GW_CFG}" ]] && ! valid_ipv4 "${GW_CFG}"; then
    echo "Error: --gw must be a valid IPv4 address: ${GW_CFG}" >&2
    exit 1
  fi
  if [[ -n "${NETMASK_CFG}" ]] && ! valid_ipv4 "${NETMASK_CFG}"; then
    echo "Error: --netmask must be a valid IPv4 address: ${NETMASK_CFG}" >&2
    exit 1
  fi
fi

# Resolve all paths to absolute before changing directory.
INPUT="$(cd "$(dirname "${INPUT}")" && pwd)/$(basename "${INPUT}")"
mkdir -p "${OUT_DIR}" "${WORK_DIR}"
OUT_DIR="$(cd "${OUT_DIR}" && pwd)"
WORK_DIR="$(cd "${WORK_DIR}" && pwd)"

REPO_DIR="${WORK_DIR}/rtlplayground-fw"

if [[ ! -d "${REPO_DIR}/.git" ]]; then
  echo "==> Cloning RTLPlayground/firmware..."
  git clone https://github.com/RTLPlayground/firmware.git "${REPO_DIR}"
fi

cd "${REPO_DIR}"
echo "==> Fetching PR #747 (2M-PCB49-V1.1) and PR #1116 (RTL8238B/C PoE)..."
git fetch origin main
git fetch origin +pull/747/head:pr-747
git fetch origin +pull/1116/head:pr-1116
git checkout -f -B mokerlink-poe-combined origin/main
git merge --no-edit pr-747
git merge --no-edit pr-1116

echo "==> Patching machine/pcb/2M_PCB49_V1_1.c for RTL8238B PoE (budget=${BUDGET_W}W, ch_rev=0x01)..."
python3 - "${BUDGET_W}" <<'PY'
import re, sys
from pathlib import Path

budget_w = int(sys.argv[1])
p = Path("machine/pcb/2M_PCB49_V1_1.c")
src = p.read_text()

if "POE_CHIP_RTL8238" not in src:
    new_src, count = re.subn(
        r"(#define\s+MACHINE_CHIPSET\s+RTL8372\b[^\n]*\n)",
        r"\1#define POE_CHIP_RTL8238\n",
        src,
        count=1,
    )
    if count != 1:
        raise SystemExit("Failed to insert #define POE_CHIP_RTL8238 in machine/pcb/2M_PCB49_V1_1.c")
    src = new_src

if ".poe =" in src:
    new_src, count = re.subn(r"(\.budget_w\s*=\s*)\d+", rf"\g<1>{budget_w}", src, count=1)
    if count != 1:
        raise SystemExit("Found .poe = in 2M_PCB49_V1_1.c but could not update .budget_w")
    src = new_src
else:
    poe_block = f"""#ifdef POE_PRESENT
\t// RTL8238B on I2C bus 0 (SCL = GPIO46, SDA = GPIO47), answers at 0x20/0x21.
\t// Front ports 1-4 map to channels 3, 2, 1, 0 of 0x20 (ch_rev = 0x01).
\t.poe = {{ .chip = POE_RTL8238, .addr0 = 0x20, .addr1 = 0x21, .n_ports = 4, .budget_w = {budget_w}, .ch_rev = 0x01 }},
#endif
}};"""
    idx = src.rfind("\n};")
    if idx == -1:
        raise SystemExit("Could not find closing '};' in machine/pcb/2M_PCB49_V1_1.c")
    src = src[:idx] + "\n" + poe_block + src[idx + 3:]

p.write_text(src)
PY

echo "==> Extracting RTL8238B PSE image from user-supplied firmware..."
python3 tools/poe/extract_pse_image.py "${INPUT}" --use rtl8238b
if [[ ! -f "stock_fw/pse_image.bin" ]]; then
  echo "Error: stock_fw/pse_image.bin was not created." >&2
  exit 1
fi

echo "==> Writing config.txt..."
if [[ "${IP_CFG}" == "dhcp" ]]; then
  {
    printf "ip dhcp\n"
    printf "passwd %s\n" "${PASSWORD}"
  } > config.txt
else
  {
    printf "ip %s\n" "${IP_CFG}"
    [[ -n "${GW_CFG}" ]] && printf "gw %s\n" "${GW_CFG}"
    printf "netmask %s\n" "${NETMASK_CFG:-255.255.255.0}"
    printf "passwd %s\n" "${PASSWORD}"
  } > config.txt
fi

if [[ "${SKIP_DOCKER_BUILD}" -eq 1 ]]; then
  if ! docker image inspect rtlplayground-dev >/dev/null 2>&1; then
    echo "Error: --skip-docker-build specified, but Docker image 'rtlplayground-dev' does not exist." >&2
    exit 1
  fi
else
  echo "==> Building Docker toolchain image (rtlplayground-dev)..."
  docker build -t rtlplayground-dev .
fi

echo "==> Building MOKERLINK_POE_2G040210GSM firmware..."
docker run --rm -v "${REPO_DIR}:/workspace" rtlplayground-dev make MACHINE=MOKERLINK_POE_2G040210GSM

FW_BIN="$(python3 - <<'PY'
from pathlib import Path
cands = sorted(Path("output/MOKERLINK_POE_2G040210GSM").glob("rtlplayground-*.bin"), key=lambda p: p.stat().st_mtime, reverse=True)
if not cands:
    raise SystemExit("No output rtlplayground-*.bin found!")
print(cands[0])
PY
)"
cp "${FW_BIN}" "${OUT_DIR}/rtlplayground-poe-2g040210gsm.bin"

cat > "${OUT_DIR}/rtlp_layout.txt" <<'EOF'
0x000000:0x07ffff fw
0x080000:0x1fffff preserve
EOF

echo "==> Verifying 512 KiB image..."
INPUT_SIZE=$(wc -c < "${INPUT}" | tr -d ' ')
python3 - "${OUT_DIR}/rtlplayground-poe-2g040210gsm.bin" "stock_fw/pse_image.bin" "${INPUT}" "${OUT_DIR}/flash_2mib.bin" <<'PY'
import hashlib, sys
from pathlib import Path

fw_path, pse_path, inp_path, full_out = map(Path, sys.argv[1:5])
fw = fw_path.read_bytes()
pse = pse_path.read_bytes()
inp = inp_path.read_bytes()

assert len(fw) == 0x80000, f"Unexpected firmware size: {len(fw)}"
assert fw[0x60000:0x60000 + len(pse)] == pse, "PSE image not found at 0x60000!"
print(f"512 KiB firmware: {fw_path} ({len(fw)} bytes)")
print(f"  sha256: {hashlib.sha256(fw).hexdigest()}")

if len(inp) == 0x200000:
    full = fw + inp[0x80000:]
    assert len(full) == 0x200000
    full_out.write_bytes(full)
    mac = full[0x1fc000:0x1fc006].hex(":").upper()
    print(f"2 MiB clip-flash image: {full_out} ({len(full)} bytes)")
    print(f"  sha256: {hashlib.sha256(full).hexdigest()}")
    print(f"  preserved MAC @ 0x1FC000: {mac}")
else:
    print(f"Input is not a 2 MiB dump ({len(inp)} bytes); skipped flash_2mib.bin.")
    print("Dump your switch's 2 MiB flash first before flashing with a CH341A clip.")
PY

echo ""
echo "Done! Output files in: ${OUT_DIR}"
if [[ "${INPUT_SIZE}" -eq 2097152 ]]; then
  printf '\nFlash ONLY the 512 KiB firmware region (preserving 0x080000..0x1FFFFF including MAC @ 0x1FC000):\n'
  printf '  sudo flashrom -p ch341a_spi -c "W25Q16.V" -l %q -i fw -w %q\n' "${OUT_DIR}/rtlp_layout.txt" "${OUT_DIR}/flash_2mib.bin"
  printf '\nRollback:\n'
  printf '  sudo flashrom -p ch341a_spi -c "W25Q16.V" -w %q\n' "${INPUT}"
fi
