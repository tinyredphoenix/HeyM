# Get the right HeyM iPhone build

**iPhone development downloads only.** The current workflow no longer builds or distributes HeyM for macOS; archived Mac artifacts from earlier runs may still be listed. The macOS runner still runs the shared Swift tests. Sign in to GitHub, open the [Apple build workflow](https://github.com/tinyredphoenix/HeyM/actions/workflows/apple.yml?query=branch%3Amain), select the latest **successful** run for `main`, and check its commit and **Summary**. Choose the link for your platform in the summary, or scroll to **Artifacts**. Every download is identified by the source commit in its run. Links expire after 30 days (or earlier if the run is deleted); older runs may have a single combined seven-day artifact. [GitHub artifact download instructions](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts).

| I want to… | Download | What I can do with it |
| --- | --- | --- |
| Preview it in an iPhone simulator | **HeyM-iOS-Simulator** | Unzip the artifact and its app ZIP. Drag `HeyM.app` onto a compatible running iPhone Simulator (iOS 17+), or use `xcrun simctl install booted /path/to/HeyM.app` followed by `xcrun simctl launch booted io.github.tinyredphoenix.HeyM`. This is not a phone build. |
| Prepare an iPhone development installation | **HeyM-iPhone-UNSIGNED** | Contains a device app ZIP and a **deliberately unsigned IPA**, packaged as `Payload/HeyM.app`. Neither installs as downloaded. No Apple identity, provisioning profile or device registration is included. |
| See the iPhone first screen | **HeyM-iPhone-Simulator-screenshots** | Light, dark and larger-text PNGs from the packaged app. These are screenshots of the simulator, not evidence of a Bluetooth connection. |

Each app download includes `SHA256SUMS.txt`. To check its *inner files* on a Mac, open Terminal at the folder containing that text file and run `shasum -a 256 -c SHA256SUMS.txt`. This checks the downloaded bytes against the recorded hashes; it is not Apple signing or notarization.

## A real iPhone

There is no App Store or TestFlight release. Choose one of the supported development routes:

- **You already have a properly signed development or release-testing build for this phone:** install it using Apple's supported tooling and the provisioning method used for that build. The unsigned CI files alone are not sufficient.
- **From source, if you choose to build it yourself:** open `HeyM.xcodeproj` in Xcode, select the HeyM target, select **Signing & Capabilities → Automatically manage signing**, choose your team and, if required, a unique bundle identifier. Pair/select your iPhone as the destination, enable Developer Mode when prompted, and run. Xcode needs an Apple account and the appropriate development profile. This is an optional manual route, not a build performed on your Mac by the CI workflow.

Do not put signing certificates, passwords, provisioning profiles or device IDs in this public repository. A distributable signed product is a separate release decision. [Apple: run on a physical device](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices) · [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device/) · [Distribute to registered devices](https://developer.apple.com/documentation/xcode/distributing-apps-to-your-development-devices).

## What a green run proves

The shared Swift tests passed; both iOS app destinations built; platform and bundle metadata were checked, along with the iPhone binary’s arm64 architecture and each package’s checksums and ZIP integrity. The iOS Simulator archive was unpacked, installed and launched on GitHub’s runner. The iPhone IPA was checked for structure, not installed on physical hardware. These checks do not establish earbud compatibility, hardware feature parity or iPhone signing. Review the light, dark and accessibility-large-text screenshots from the same run before distributing a development build; the smoke check tests process survival, not visual quality.

For real hardware, pair the OPPO Enco Air5 Pro normally in system Bluetooth settings, keep the case and buds nearby, then open HeyM and request the check. Confirm each reported reading/control with the actual device; ordinary audio pairing alone does not prove the settings channel works. No firmware, reset or hidden device commands are part of this checklist.

## Preparing a signed distribution later

An active Apple Developer membership is necessary for many distribution options but does not sign this build. For TestFlight, a maintainer must register the bundle ID, choose the team, archive with Apple Distribution signing, and separately authorize upload to App Store Connect. No release has been submitted. Keep credentials in the owner's keychain or a restricted, protected release environment, never in source, PR jobs, or build artifacts. [Apple: distribution](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases).
