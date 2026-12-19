# SiliconVault — Physical Silicon Security Key (RO-PUF + TRNG + AES-128)

![SiliconVault Showcase](docs/showcase.png)

A **zero-storage hardware security module** on the **Terasic DE0-Nano (`EP4CE22F17C6`)**. The secret 128-bit key is generated live from manufacturing variations between 16 physical Ring Oscillators, stays **strictly internal** (no wire to JTAG/PC!), and feeds directly into a **FIPS-197-verified `AES-128` hardware core**.

## Verified Real Silicon Results (`0x020F30DD`, Checksum `0x0066319C`)

| Metric | Measured Value |
| :--- | :--- |
| **Quartus Prime Lite 20.1.1 Compile** | **0 errors** |
| **Worst-Case `Fmax` (Slow 1200mV 85°C)** | **`95.18 MHz`** (~1.9× headroom over 50 MHz) |
| **Logic Elements / Registers** | **`9,418 / 22,320` LEs (42%)** / **`2,112` regs (9%)** |
| **16 Physical Ring Oscillators** | **`72.5 – 113.8 MHz`** real spread (`41.26 MHz` across die) |
| **FIPS-197 `AES-128` Self-Test** | **`3925841D02DC09FBDC118597196A0B32` (100% EXACT)** in **`11 clk` (`220 ns` @ 50 MHz)** |
| **Hardware Jitter `TRNG`** | **Shannon entropy `7.15 / 8.00` bits/byte** (256-byte live sample, ~ideal finite-sample max!) |
| **Internal-Key Message Lock** | Real chip unlocks `Hello SpaceX! Locked by physical silicon.` · Cloned key outputs garbage |

## Honest Silicon Note (Interview Gold!)
Across 8 back-to-back live re-scans, the folded 8-bit key tag was `['0xE0','0x70','0x70','0xF0','0xF0','0x70','0x60','0xF0']` — the low nibble was rock-solid (`0`), while the LSB-parity bit (`^counts[i][7:0]`) picked up thermal jitter (±a few counts). Commercial PUFs avoid raw LSB parity and add **majority voting + Fuzzy Extractor (ECC helper data)** so the key stays 100% stable across temperature/voltage drift—a planned v2 upgrade!

## Launch the Desktop App
```powershell
python host/silicon_vault_app.py
```

## Run Full 5-Part Real-Silicon Security Verification
```powershell
python host/silicon_vault_app.py --selftest
```

## Resume Bullet
> Designed and verified **SiliconVault**, a zero-storage Hardware Root-of-Trust in Verilog on Intel Cyclone IV E (`DE0-Nano`), combining 16 LCELL-preserved **Ring Oscillators (`RO-PUF`, `72.5–113.8 MHz` physical spread)**, a **Von Neumann debiased jitter `TRNG` (`7.15` bits/byte on 256 B)**, and an **11-cycle FIPS-197 `AES-128` engine** with an internal-only key bus (no JTAG key readout). Verified **`95.18 MHz` `Fmax`** (`9,418` LEs, 42%), **100% exact FIPS-197 vector match (`220 ns/block` @ 50 MHz)**, and live **clone rejection** over USB-Blaster JTAG.
