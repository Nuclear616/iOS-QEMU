# iOS QEMU

**Old iPhones and iPads, running inside your iPhone.** iOS QEMU is an app that emulates real Apple devices: pick an iOS version, tap **Get**, and Apple's own iOS from back then starts on your screen, with its Home screen, its apps, its Settings and its Safari.

It is not a theme or a remake. The original system runs on an emulated iPhone, from iPhone OS 1.0 of 2007 to iOS 16.

![The app: your devices, the versions to choose from, and the settings](docs/app.png)

## Compatibility

✅ works, and was tried with this app · 🟢 should work, but few or none of these were tried with this app · 🛠️ in progress · 💡 could come later · ❌ not planned

| iOS version | Device | Status |
| --- | --- | --- |
| iPhone OS 1.0, 1.0.1, 1.0.2, 1.1.1, 1.1.2, 1.1.3, 1.1.4 | iPhone (the first one) | ✅ |
| iPhone OS 2.0, 2.0.1, 2.1, 2.2, 2.2.1 | iPhone, iPhone 3G | ✅ |
| iPhone OS 2.0.2 | iPhone, iPhone 3G | ❌ nobody has published the keys of its files |
| iPhone OS 3.0, 3.0.1, 3.1, 3.1.2, 3.1.3 | iPhone, iPhone 3G | ✅ |
| | iPhone 3GS | ✅ 3.1.3, 🟢 the others |
| iOS 4.0 to 4.2.1 | iPhone 3G | ✅ |
| iOS 4.0 to 4.3.5 | iPhone 3GS, iPhone 4 | 🟢 |
| iOS 5.0 to 5.1.1 | iPhone 3GS, iPhone 4 | 🟢 |
| iOS 6.0 to 6.1.6 | iPhone 3GS (all), iPhone 4 (up to 6.1.3) | ✅ 6.1.3 on the iPhone 4, 🟢 the others |
| iOS 6.1.3 | iPhone 4S | ✅ experimental, without Cydia |
| iOS 7.0 to 7.1.2 | iPhone 4 | ✅ 7.1.2, 🟢 the others |
| iOS 8.0, 8.2, 8.4.1 | iPhone 5 | ✅ experimental |
| iOS 9.0, 9.1, 9.2.1, 9.3.5 | iPhone 5 | ✅ experimental |
| iOS 10.3.4 | iPhone 5 | ✅ experimental, without Cydia |
| iOS 11.4.1 | iPhone 5s | ✅ experimental, drawn by your graphics chip |
| **iOS 12.5.8** | iPhone 5s | ✅ experimental, drawn by your graphics chip, on the same kernel as iOS 11 |
| **iOS 13.7** | iPhone SE (the first one) | ✅ experimental, drawn by your graphics chip, with Sileo |
| **iOS 14.8** | iPhone SE (the first one) | ✅ experimental, drawn by your graphics chip, with Sileo |
| **iOS 15.8.8** | iPhone SE (the first one) | ✅ experimental, drawn by your graphics chip, with Sileo and AppSync Unified |
| **iOS 16.6** | iPhone SE (the first one) | ✅ experimental, drawn by your graphics chip, with Sileo and AppSync Unified |
| iOS 5 and 7 to 9 | iPhone 4S | 💡 the device is there, each version needs its own work |
| iOS 17 and later | iPhone XR and later | ❌ for now: needs a newer kernel and a much faster iPhone |

| iPadOS version (needs an iPad) | Device | Status |
| --- | --- | --- |
| iPadOS 3.2, 3.2.1, 3.2.2 | iPad (the first one) | ✅ |
| iPadOS 4.2.1, and 4.3 to 4.3.5 | iPad | ✅ |
| iPadOS 5.0, 5.0.1, 5.1, 5.1.1 | iPad | ✅ |
| iPadOS 6.1.3 and 7.1.2 | iPad, which Apple never made them for | ✅ put together on your device |
| iPadOS 12 or 16 | a 64-bit iPad | 💡 some chance, after the iPhone's |

Each version that you get is a device of its own, with its own apps, settings and storage, and stays as you left it. "Could come later" is a guess, not a promise.

## What works

- **Touch, Home button, volume, power and sound**, with haptics for the Home button
- **Internet over Wi-Fi.** Secure connections work with the certificates of today, and Safari shows modern pages that it couldn't open any more
- **Cydia** on almost every version up to iOS 11, and **Sileo** on iOS 12 and later, each with tweaks (Substrate or ElleKit) and a safe mode
- **Your own apps**, from `.ipa` files that aren't encrypted (up to iOS 10, and on iOS 15 and 16, where AppSync Unified installs them), and a **file editor** for the device's file system
- **Your iPhone's camera, battery level and charger**, seen by the emulated device
- **A simulated cellular network** in the status bar, with the name and the bars that you choose. It can't make calls
- **Performance, Balanced or Quality**, depending on what matters to you
- **Themes**: iOS 6, iOS 7, iOS 18, Liquid Glass and seven more, with your own colors, background, letters and app icon

## What you need

- An iPhone or iPad with iOS 17 or later, and a way to install an unsigned `.ipa`, for example SideStore
- **JIT**, without which emulating is far too slow. iOS gives it only to apps with a debugger attached, so the app has an enabler built in (iOS 17.4 or later); StikDebug and SideStore work too. [How to turn it on](docs/HOW-IT-WORKS.md#enabling-jit)
- Free storage: from about 1 GB for the first versions to 9 GB for iOS 11 and 12, 11 GB for iOS 13, 16 GB for iOS 14, and 18 GB while iOS 15 or 16 is set up (it keeps about 11 GB)

## Getting started

1. Install the `.ipa` and keep its app extensions if your tool asks.
2. Open **JIT** on the Home page and turn it on. It stays on until you close the app.
3. Go to **iOS Versions**, choose one, and tap **Get**. The app downloads it from Apple, in eight parts at a time, and sets the device up. If you close the app meanwhile, the download pauses, and continues when you ask for it; **Cancel** deletes it.
4. Tap **Start**.

## Good to know

- Newer versions need more from your iPhone. iPhone OS 1 to iOS 6 run best; iOS 7 to 10 are noticeably slower. iOS 11 and later draw with your iPhone's graphics chip. iOS 16 is by far the heaviest and still slow; it has widgets and see-through backgrounds only with **Quality**.
- Some things can't work: calls and messages, Siri, Touch ID, and getting apps from the App Store. Apple only gives its content to devices that sign for it with Apple's copy protection (FairPlay), which does not run here.
- The app contains no Apple software. It gets each version from Apple's servers, or from a file that you give it.
- Most versions were tested on a computer, and only some on a real iPhone. If something is off, the list of [known limitations](docs/HOW-IT-WORKS.md#current-limitations) may explain it.

## Behind it

The app stands on the work of others: [QEMU](https://www.qemu.org), [devos50's qemu-ios](https://github.com/devos50/qemu-ios), [Light Touch](https://github.com/samhenrigold/LightTouchMac) by Sam Henri Gold, [ios-sweet](https://github.com/asoft-ios/ios-sweet) for 64-bit iOS, [StikJIT](https://github.com/StikDebug/StikJIT) with [idevice](https://github.com/jkcoxson/idevice) for JIT, and [ANGLE](https://chromium.googlesource.com/angle/angle) for graphics. [How iOS QEMU works](docs/HOW-IT-WORKS.md) explains all of it, and how to build the app.

Made with the help of Claude.

This project has nothing to do with Apple. iPhone, iPad and iOS are Apple's trademarks.
