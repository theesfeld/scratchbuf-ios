# Privacy Policy — `scratchbuf` (`*scratch*`) for iOS & iPadOS

**Effective Date:** December 19, 2026  
**Copyright & License:** Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> · MITNC-1.0 (`LicenseRef-MITNC-1.0`)

`scratchbuf` is 100% offline, source-available ([MITNC-1.0](LICENSE)), and collects **zero user data**.

- **Zero Data Collection:** `scratchbuf` does not collect, transmit, sell, or share any personal information, usage telemetry, analytics, crash reports, advertising identifiers, or scratch buffer text.
- **Zero Network Requests:** `scratchbuf` makes **zero network calls** and contains zero third-party analytics SDKs and zero advertising networks. Every calculation, unit conversion, Markdown highlight, and Org-mode fold runs strictly on your device.
- **On-Device & Optional Files / iCloud Drive Storage:** Your `*scratch*` buffer, archive snapshots, fold states, and preferences are stored locally on your device. Home Screen and Lock Screen widgets, Control Center controls, Siri/App Intents, and the Share Extension communicate strictly on-device via the private App Group container (`group.com.theesfeld.scratchbuf`, with an encrypted Keychain fallback). Optional Biometric Lock (Face ID, Touch ID, or device Passcode) is evaluated solely on-device via Apple's LocalAuthentication framework and never leaves your device. If you explicitly link a user-selected Files or iCloud Drive plain-text file (`.txt`, `.md`, or `.org`) or Sync Folder, synchronization occurs exclusively through Apple's Files / iCloud Drive framework under Apple's privacy policy.
- **Contact & Support:** Questions or issues can be filed at https://github.com/theesfeld/scratchbuf-ios/issues.
