# Lab599 Utility 2.303 (Build 309)

This pre-release updates automatic DXCC entity recognition in FT8/FT4 using the ARRL January 2026 current-entity prefix list. It is ad-hoc signed, not Apple notarized.

## Highlights

- Callsign lookup now uses the bundled ARRL prefix mapping and entity metadata for country name, flag and continent.
- Expanded prefix ranges, abbreviated prefixes and portable callsign forms such as `EA3/K1ABC` are resolved using the most specific matching prefix.
- Prefix footnote numbers are not treated as callsign digits. Shared or missing prefixes remain unresolved instead of being assigned to an unsupported entity.
- The 340-entity selector/catalog from 2.302 remains included.

The ARRL table supports unique automatic resolution for 308 of its 340 current entities. The remaining entries either have no listed prefix or share one in the table; the application reports these as International when the callsign alone cannot determine the entity.

## Validation

The universal arm64/x86_64 application built successfully as version 2.303, build 309. The bundled catalog contains 340 entities and 308 entities with a unique automatic prefix mapping. The full test suite and end-to-end updater scenarios were not run for this release. No physical radio or RF transmission was used. The app is locally signed, not Apple notarized.

## Download

`Lab599-Utility-2.303.zip` contains the macOS 12+ application for Apple Silicon and Intel. Compare its SHA-256 with `Lab599-Utility-2.303.zip.sha256`. Manufacturer firmware is not included.
