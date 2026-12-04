# Lab599 Utility 2.302 (Build 308)

This pre-release updates the DXCC entity catalog in the FT8 alert selector. It is ad-hoc signed, not Apple notarized.

## Highlights

- **DXCC catalog**: Replaced the incomplete selector list with all 340 current entities from the ARRL January 2026 DXCC list. Each record carries the published entity name, prefix, DXCC entity code, continent, ITU zone and CQ zone.
- **Source attribution**: The catalog is bundled as a versioned JSON resource and included in the corresponding source archive.

The alert selector now offers the complete official entity list. Automatic callsign-to-entity resolution still uses the app's existing prefix resolver; the ARRL table's shared and abbreviated prefixes do not by themselves establish every portable-call mapping.

## Validation

The universal arm64/x86_64 app built successfully. The bundled catalog contains 340 records with 340 unique DXCC codes. No physical radio or RF transmission was used. The full test suite and end-to-end updater scenarios were not run for this release.

## Download

`Lab599-Utility-2.302.zip` contains the macOS 12+ app for Apple Silicon and Intel, English and Persian guides, and license notices. Compare its SHA-256 with `Lab599-Utility-2.302.zip.sha256`. The app is locally signed, not Apple notarized. Manufacturer firmware is not included.
