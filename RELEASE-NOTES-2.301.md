# Lab599 Utility 2.301 (Build 307)

This pre-release updates Lab599 Utility with expanded radio-family support, refined digital and telemetry workflows, and signed in-app updates. It is ad-hoc signed, not Apple notarized.

## Highlights

- **Lab599 Radio Family**: Added model-aware support for TX-500, TX-500MP, TX-500 PRO, and TX-500 PRO ALTAI across firmware catalog verification, CAT connection guidance, and documentation.
- **FT8 / FT4 & Audio**: Improved digital audio engine stability, receive recovery, and station layout controls.
- **Telemetry & CAT**: Refined real-time telemetry parsing, rolling averages, and CAT diagnostics.
- **Application Updates**: Signed Ed25519 updates remain available in **Settings → Station → Application Updates** (`https://lab599-utility.asis.sh/updates/appcast.xml`).

Validation uses simulated serial devices, isolated data stores, and disposable local app copies. No RF transmission is part of release testing. Physical radio, firmware, audio-interface, and cloud-provider behavior retain their documented limits.
