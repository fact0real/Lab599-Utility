# LAB599 CAT Rev. 4 — Model Matrix, MP Commands & Verified Behavioral Rules

Source: `TX-500_series_dev_guide_en.docx` (LAB599 CAT Protocol, Revision 4), cross-referenced against [PROTOCOL-SCOPE.md](PROTOCOL-SCOPE.md) and firmware RE in [tx500_cat_and_tx_mod_re_fa.md](../../analysis/tx500_cat_and_tx_mod_re_fa.md).

> **Note:** For SWR calibration on `RM1`, continue using the hardware-verified lookup table in `TX500TelemetryEngine.m` (`2 dots = 1.6`, `4 dots = 2.3`, `5 dots = 2.8`, `8 dots = 5.5`), which is more accurate than the linear `dots / 2.92 + 1` approximation in the dev guide.

---

## 1. Model IDs & Capability Matrix

Determine the model once at session start with `ID;` (`ID\d{3};`). Unsupported commands are **silently ignored** by the radio (producing timeouts instead of error frames).

| Command / Feature | `500` (DISCOVERY) | `501` (TX-500PRO) / `502` (PRO ALTAI) | `505` (TX-500MP) | `019` (TS-2000 Mode) |
| --- | --- | --- | --- | --- |
| `FA` (VFO A freq) | yes | yes | yes | yes |
| `FB` (VFO B freq) | yes | **no** | **no** | yes |
| `FR` / `FT` | yes | yes (0, 2 only) | yes (0, 2 only) | yes |
| `MD` (Mode) | yes | yes | yes | yes (6-digit operand) |
| `FL` (Filter) | yes | yes | yes | n/a |
| `VV` (VFO A=B) | yes | **no** | **no** | no |
| `SP` (Split) | yes | **no** | **no** | no |
| `RT` (RIT) | yes | **no** | **no** | yes |
| `XT` (XIT) | yes | **no** | **no** | no |
| `BU` / `BD` (Band up/down) | yes | **yes** | **no** | no |
| `AC` (Internal ATU) | **no** | **no** | **yes** | no |
| `CT` / `CN` (CTCSS) | **no** | **no** | **yes** | no |
| `MR` / `MW` (Memory) | yes | yes | yes | no |
| `TM` (Time) | yes | yes | yes | no |
| `TO` (Tuner tone) | yes | yes | yes | no |

**Unknown ID fallback:** Treat an unknown ID as minimal capability (`ID`, `FA`, `FR`, `FT`, `MD`, `IF`) and never assume `AC` or `FB`.
**TS-2000 mode (`019`):** Never mix LAB599 and TS-2000 commands in one session; reject `XL`/`XS` operations when `ID == 019`.

---

## 2. TX-500MP (`505`) Specific Commands

### `AC` — Internal Antenna Tuner
- Format: `AC0<P2><P3>;` (`P2`: `0`=AT OFF, `1`=AT ON; `P3`: `0`=stop tuning, `1`=start tuning / answer: `1`=tuning in progress).
- Practical forms: `AC000;` / `AC010;` (enable/stop), `AC011;` (start tuning).
- Critical write: confirm by polling `AC;` and checking `P2`/`P3`; do not spam repeated start commands.

### `CT` & `CN` — CTCSS
- `CT0;` / `CT1;` turns CTCSS off/on. Also reflected in `IF` P13 (`0`=off, `2`=CTCSS) and P14 (`00..99`).
- `CN<nn>;` (`00..99`, 2 digits with leading zero, e.g. `CN05;`). Do not confuse CTCSS with `TO` (external tuner tone).

CTCSS Tone Table (`00`–`41`, Hz; `42`–`99` are extended MP indices):

| No. | Hz | No. | Hz | No. | Hz |
| --- | --- | --- | --- | --- | --- |
| 00 | 67.0 | 14 | 107.2 | 28 | 173.8 |
| 01 | 69.3 | 15 | 110.9 | 29 | 179.9 |
| 02 | 71.9 | 16 | 114.8 | 30 | 186.2 |
| 03 | 74.4 | 17 | 118.8 | 31 | 192.8 |
| 04 | 77.0 | 18 | 123.0 | 32 | 203.5 |
| 05 | 79.7 | 19 | 127.3 | 33 | 206.5 |
| 06 | 82.5 | 20 | 131.8 | 34 | 210.7 |
| 07 | 85.4 | 21 | 136.5 | 35 | 218.1 |
| 08 | 88.5 | 22 | 141.3 | 36 | 225.7 |
| 09 | 91.5 | 23 | 146.2 | 37 | 229.1 |
| 10 | 94.8 | 24 | 151.4 | 38 | 233.6 |
| 11 | 97.4 | 25 | 156.7 | 39 | 241.8 |
| 12 | 100.0 | 26 | 162.2 | 40 | 250.3 |
| 13 | 103.5 | 27 | 167.9 | 41 | 254.1 |

---

## 3. Verified Behavioral Rules & Quirks

1. **Silent range clamping:** The radio accepts out-of-range values and clamps them silently (`GT 000 → 001`, `NL 030 → 040`, `VD 0000 → 0100`). Always trust the read-back value over the written value.
2. **Preamp (`PA`) / Attenuator (`RA`) mutual exclusion & width:**
   - `RA` requires **2 digits** (`RA00;` or `RA01;`); `RA1;` is ignored on Discovery.
   - Required order:
     - OFF: `PA0;` → `RA00;`
     - PRE: `RA00;` → `PA1;`
     - ATT: `PA0;` → `RA01;`
3. **VFO & Split (`FR`/`FT`/`SP`):**
   - Changing `FR` alone on Discovery can also change the transmit VFO. Send `FR` and `FT` as a pair when switching VFOs.
   - When clearing split, send `SP0;` **before** `FT;`.
4. **Mode (`MD`) side effects:**
   - Re-read `FL` and `FA`/`IF` after `MD` (filter cells are per-mode, and `MD` can alter memory slot frequency).
   - Squelch (`SQ0nnn;`) is stored per mode group (SSB/AM vs FM) — do not re-send `SQ` after `MD`.
5. **Monitor (`MO`) polarity inversion:** `MO0;` = monitor **ON** (audible); `MO1;` = **muted**.
6. **TX/RX truth source:** Do **not** poll or trust `PT;` after `TX;` (it can stay `PT1` for several seconds after returning to RX). Use `IF` P8 (0-based body index `28`) as the sole source of truth.
7. **Memory slot (`MR`/`MW`) emptiness:** An empty slot reports `frequencyHz == 0` with `mode = 2` (USB). Always test emptiness by `frequencyHz == 0`, never by `mode == 0`.
8. **Framing & whitespace:**
   - `IF` has 5 real padding spaces at body indices `13..17`; never `strip()`/`trim()` before positional parsing.
   - `VL;` returns a 5-char space-padded string (e.g. `VL13.1 ;`); accept trailing space and variable decimal position.
   - `BY;` on Discovery ignores squelch when `SQ == 0`; only show BUSY in UI when `SQ > 0`.
9. **Tuner tone (`TO`):** Never send `CG` to set tone power (that overwrites the operator's menu setting).
10. **Numeric conversions:**
    - `AG0` (`0..250`) ↔ UI (`0..100`): `round(cat / 2.5)` / `round(ui * 2.5)`.
    - `RG` (`0..100`) ↔ dB (`-51..+5`): `(rg * 56) / 100 - 51` (integer division).
    - `SM0` TX (`0..24`, `20 = 100%`): `min(100, round(raw * 100 / 20))`.
