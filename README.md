# HeyM

HeyM is an independent SwiftUI companion for changing earbud settings on Mac and iPhone. The first target is the **OPPO Enco Air5 Pro**. Pair the earbuds normally for audio; HeyM works on the separate connection used for settings. No account or cloud service is required. The official Android app is not bundled.

| Platform | What is implemented |
| --- | --- |
| macOS 14+ | Checks the product identity and reported capabilities before enabling noise mode or EQ. Reads left, right, and case battery levels when the earbuds report them; missing values stay unknown. |
| iOS 17+ | Inspects the available Bluetooth settings channel on request. This is read-only: HeyM cannot yet change settings on iPhone. |

This is a development build, not a replacement for every HeyMelody feature. The Mac controls and the iPhone inspection have not been tested with physical earbuds. A successful build checks the software, not hardware compatibility.

**Builds:** Open [Apple build on GitHub Actions](https://github.com/tinyredphoenix/HeyM/actions/workflows/apple.yml), choose a successful run, and look under **Artifacts** for the macOS, iOS Simulator, and unsigned iOS device apps. An iPhone device build needs Apple signing and provisioning before it can be installed. For real hardware, pair the earbuds in system Bluetooth settings and grant HeyM Bluetooth access when prompted.

**References:** [OPPO’s model page](https://www.oppo.com/en/accessories/enco-air5-pro/), Apple’s [IOBluetooth](https://developer.apple.com/documentation/iobluetooth) and [Core Bluetooth](https://developer.apple.com/documentation/corebluetooth) documentation, and independent interoperability notes from [Enco Console](https://github.com/dev-rajh/enco-console) and [OppoPods](https://github.com/Leaf-lsgtky/OppoPods). Those projects are research references, not dependencies or evidence that HeyM works on a given device. HeyM is not affiliated with OPPO.
