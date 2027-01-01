# Versions

Everything that must move together. Update whenever a submodule or a tool changes. `scripts/env.sh` must match.

| Component | Version | Reference |
|---|---|---|
| Commander X16 core (upstream) | v1.4 `3a22474447b610a30bbdc9a2f6b78fab7ce5e949` (submodule `CORE/x16_mister/`) | https://github.com/vinej/x16_mister |
| MiSTer2MEGA65 | V2.0.1 + README commits, `master` `7096eea23c72f0538783e0c6087b0ca4a0f607bd` | https://github.com/sy2002/MiSTer2MEGA65 |
| QNICE (submodule `M2M/QNICE`) | `2eb27dd58967dd95ffdce15304eb5b7143f14d4d` (as pinned by M2M) | https://github.com/sy2002/QNICE-FPGA |
| Vivado | 2022.2 | |
| mega65-tools (`coretool`, `m65`) | `44c63d2` | https://github.com/MEGA65/mega65-tools |
| oss-cad-suite (GHDL, Verilator, Icarus, Yosys, GTKWave) | 2026-12-15 | https://github.com/YosysHQ/oss-cad-suite-build |
| cc65 (`ca65`, `ld65`) | 2.19 `568b49d` | https://github.com/cc65/cc65 |

X16 ROM (never included): release R49 `ac5356c5`, 262,144 bytes, SHA-256 `b81654cc8c87ed96e3ffc7c8e7c312c9f3b7b870c7bb34de61e61eac931b819a`.
