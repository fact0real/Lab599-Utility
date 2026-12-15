# Lab599 Utility 2.304 (Build 310)

This pre-release replaces the free-form firmware update layout with a clear, gated 8-step firmware update guide. It is ad-hoc signed, not Apple notarized.

## Highlights

- **Guided 8-step firmware update workflow:** The Firmware Update view now presents eight sequential steps with live status indicators (`✓ Done`, `● Current`, `○ Next`), enforcing each prerequisite in order before enabling the next action:
  1. Connect stable 9–15 V DC power and turn on the radio normally.
  2. Connect the supplied CAT cable to the Mac and select its `/dev/cu.*` port.
  3. Obtain a reviewed firmware file (`Download from Lab599` or `Choose .fw`).
  4. Compare the pictured target with the physical radio and confirm the printed model.
  5. Check radio voltage while the transceiver is on (9–15 V DC).
  6. Verify the radio over CAT (`LAB599` protocol at 9600 baud).
  7. Power off, enter firmware loader mode (showing model-specific key-sequence guidance when applicable), and confirm `"The loader is waiting..."` on the radio display.
  8. Run `Update Firmware` within 10 minutes of CAT verification, keep power and CAT connected through 100% completion and the final `OK`, then restart and verify the version.
- **Documentation:** Added the CAT Rev. 4 model capability matrix and implementation rules (`docs/CAT-REV4-MODEL-MATRIX-AND-RULES.md`) and updated `docs/PROTOCOL-SCOPE.md`.

## Validation

The universal `arm64`/`x86_64` application built successfully as version `2.304`, build `310`, and passed `codesign --verify --deep --strict`. `tests/run-firmware-catalog-security-tests.sh` and `tests/run-app-updater-tests.sh` passed. No physical radio or RF transmission was used. The app is locally signed, not Apple notarized.

## Download

`Lab599-Utility-2.304.zip` contains the macOS 12+ application for Apple Silicon and Intel. Compare its SHA-256 with `Lab599-Utility-2.304.zip.sha256`. Manufacturer firmware is not included.
