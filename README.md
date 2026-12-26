# MokerLink POE-2G040210GSM RTLPlayground + PoE Builder

Automated build script to compile [RTLPlayground](https://github.com/RTLPlayground/firmware) with **software-controlled `RTL8238B` PoE** for the **MokerLink `POE-2G040210GSM`** (PCB `2M-PCB49-V1.1`, `RTL8372`, 4× 2.5G PoE + 2× 10G SFP+, Winbond `W25Q16JVSIQ`).

> **Legal note:** This repository contains **no proprietary firmware, stock flash dumps, or Realtek PSE blobs**. You must supply your own official MokerLink firmware `.bin` or a 2 MiB CH341A dump from your own switch.

## Hardware Verified
Tested live on two physical `POE-2G040210GSM` (`2M-PCB49-V1.1`) units:
- DHCP boot with factory MAC preserved at `0x1FC000`
- `RTL8238B` PSE image upload at cold boot (`ch_rev = 0x01`, `addr0 = 0x20`, `addr1 = 0x21`, `n_ports = 4`, `budget_w = 65`)
- Live Class 4 PoE power delivery and telemetry (V / mA / W) + 2.5G RJ45 + 10G SFP+
- Optional UniFi adoption via [`dragoman` PR #114](https://github.com/wmcparla/dragoman/pull/114)

## Prerequisites
- `git`, `docker`, `python3`
- `flashrom` + **CH341A** USB programmer with **SOIC-8 clip** (for first install and backup)

## 1. Back Up Your Stock 2 MiB Flash First

> **WARNING:** The `POE-2G040210GSM` has an **internal mains PSU**. Unplug it and allow capacitors to discharge before opening the case or attaching a clip.

Clip onto **`U6` (Winbond `W25Q16JVSIQ`)** with Pin 1 (red wire) aligned to the molded dimple / white PCB dot, then dump **twice** and confirm identical SHA-256 hashes:

```sh
sudo flashrom -p ch341a_spi -c "W25Q16.V" -r stock_dump1.bin
sudo flashrom -p ch341a_spi -c "W25Q16.V" -r stock_dump2.bin
shasum -a 256 stock_dump1.bin stock_dump2.bin
```

## 2. Build the Firmware

From your 2 MiB stock dump (recommended — also produces a ready-to-flash `flash_2mib.bin` preserving `0x1FC000` MAC):

```sh
./build.sh --input /path/to/stock_dump1.bin
```

Or from an official MokerLink firmware update `.bin`:

```sh
./build.sh --input /path/to/POE-2G040210GSM_V100.9.21.1.12.bin
```

Options:
- `--ip dhcp` (default) or `--ip 192.168.1.52 --gw 192.168.1.1 --netmask 255.255.255.0`
- `--password <pass>` (default: `admin`; 1–20 bytes, no newlines; RTLPlayground uses password-only login)
- `--budget <watts>` (default: `65`, range `1–255`)
- `--out <dir>` (default: `./output`)
- `--work <dir>` (default: `./work`)
- `--skip-docker-build` to reuse an existing `rtlplayground-dev` Docker image

## 3. Flash Only the 512 KiB Region

```sh
sudo flashrom -p ch341a_spi -c "W25Q16.V" -l output/rtlp_layout.txt -i fw -w output/flash_2mib.bin
```

Using `-l output/rtlp_layout.txt -i fw` erases/writes **only** `0x000000–0x07FFFF` and leaves `0x080000–0x1FFFFF` (including your factory MAC at `0x1FC000` and OEM sector at `0x1FD000`) untouched.

Future RTLPlayground updates can be installed directly through the RTLPlayground web UI.

### Rollback to Stock
```sh
sudo flashrom -p ch341a_spi -c "W25Q16.V" -w stock_dump1.bin
```

## Optional: UniFi Management (`dragoman`)

A sample Docker Compose setup is included in [`dragoman/`](dragoman/) to adopt switches running this firmware into a UniFi Network controller (including Cloud Gateways like UCG-Fiber) using [`wmcparla/dragoman` PR #114](https://github.com/wmcparla/dragoman/pull/114). It starts in safe dry-run mode (`RTLP_APPLY=0`).

*(Note: changes sent with `RTLP_APPLY=1` apply in RAM on the switch — save in the RTLPlayground web UI to persist across reboots.)*

## Upstream Credits
- [`RTLPlayground/firmware` PR #747](https://github.com/RTLPlayground/firmware/pull/747) — `2M-PCB49-V1.1` board support
- [`RTLPlayground/firmware` PR #1116](https://github.com/RTLPlayground/firmware/pull/1116) — `RTL8238B/C` PoE driver and `extract_pse_image.py`
