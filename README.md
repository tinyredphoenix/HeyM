# HeyM

HeyM is an independent SwiftUI earbud companion for **iPhone (iOS 17+)**, initially targeting the **OPPO Enco Air5 Pro**. Pair your earbuds normally in iOS Bluetooth settings. HeyM attempts to establish a separate Bluetooth Low Energy settings session, without changing the audio pairing. No account or cloud service is required. The official HeyMelody Android app is not bundled.

The current development builds are iOS-only. The earlier Mac target is retained in the source, but is not built or distributed by the current workflow. For macOS, [Amplura](https://github.com/amarsakore/Amplura) is a separate upstream project, not a bundled component of HeyM.

## Device controls under development

A listed feature is an implemented **candidate** for the exact Air5 Pro, not proof that it works on every earbud or firmware. HeyM requires a positively identified model, a valid control session, and actual capability and setting replies before offering the corresponding controls. Unsupported or unread values are not treated as off, and writes are followed by device readback where supported.

| Area | Implementation and limits |
| --- | --- |
| Connection and battery | Discovers the settings service and reports why no supported channel was found. Reads left, right and charging-case levels/charging state when supplied by the earbuds. The ordinary Bluetooth name or audio pairing alone does not prove a settings connection. |
| Noise control | Off, noise cancellation and transparency; cancellation strength includes Smart ANC. Controls require a recognized model-specific noise-mode reply. |
| Sound control | Default/balanced, bass and vocals presets; reads supported existing custom EQ profiles, including model-reported band frequencies, gain range and present gains. Can select or edit an existing reported profile; creating/deleting profiles without a verified template is not implemented. |
| Spatial and gaming | OPPO Alive Audio on/off (the Air5 Pro does not have head tracking), low-latency game mode and separate gaming-sound settings when the earbud reports those switches. |
| Earbud options | In-ear detection, dual connection, smart/adaptive volume, personalized noise and bass enhancement, each gated on a live setting reply rather than assumed model support. |
| Touch and slide controls | Reads reported gesture assignments. Changes are restricted to corroborated actions for existing double-tap and slide assignments; full gesture customization is not implemented. |
| Earbud fit test | User-initiated; requires both earbuds worn and the device to advertise the fit-result event. Shows actual left/right replies, handles timeout/cancellation, and requests a stop when finished. No synthetic fit results on a physical iPhone. |
| Find earbuds | User-confirmed tone request only when the capability and fresh out-of-ear, out-of-case status for both buds are reported. HeyM attempts to stop after 10 seconds or on cancellation, route change, interruption or backgrounding. A lost Bluetooth link can prevent confirmation. Keep both buds out until the sound actually stops. |

Proprietary headset/microphone diagnostics, hearing personalization/Golden Sound, firmware updates, full gesture parity and unconfirmed model-specific settings remain outside the verified implementation. An ordinary iPhone microphone test is not equivalent to OPPO's proprietary earbud diagnostics. OPPO documents that LHDC/Hi-Res and AI Translate have platform limitations; the iOS build does not add those features.

**Hardware compatibility is not established.** An earlier real-phone attempt detected the Air5 Pro name but did not establish its settings channel. Current discovery and feature implementations need a new test with the physical Air5 Pro before any claim of working controls or HeyMelody parity. The Android app's settings protocol also has a classic Bluetooth transport that an ordinary iOS Core Bluetooth app cannot assume it can access.

## Downloads and verification

[Choose the iPhone Simulator or unsigned iPhone package](Documentation/Downloads.md). The guide explains which files run on which devices, the signing still required for a real iPhone, and what CI verifies. The screenshot artifact includes the disconnected launch in light, dark and larger-text modes and explicitly labelled synthetic connected dashboard and feature-page previews. The fixture is compiled into the Simulator target only, not the iPhone IPA. Simulator previews and software tests do not prove Bluetooth compatibility. The IPA is deliberately unsigned; an appropriate development or distribution signature/provisioning is still required.

## References and attribution

- [OPPO Enco Air5 Pro product details](https://www.oppo.com/in/accessories/enco-air5-pro/), including platform-specific feature limitations.
- Apple’s [Core Bluetooth](https://developer.apple.com/documentation/corebluetooth) documentation.
- Independent interoperability research from [Amplura](https://github.com/amarsakore/Amplura) ([third-party license notices](THIRD_PARTY_NOTICES.md)), [Enco Console](https://github.com/dev-rajh/enco-console) and [OppoPods](https://github.com/Leaf-lsgtky/OppoPods). These are references, not runtime dependencies or evidence that HeyM works on a physical iPhone.
- Independently interpreted protocol and feature metadata from a locally supplied HeyMelody Android installation package; no proprietary source implementation, application assets or model whitelist are distributed. The precise model feature configuration is not established from generic Android app resources alone.

HeyM is not affiliated with OPPO.
