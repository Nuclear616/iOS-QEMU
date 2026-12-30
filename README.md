# iOS QEMU

**Old iPhones and iPads, running inside your iPhone.** iOS QEMU is an app that emulates real Apple devices: pick an iOS version, tap **Get**, and Apple's own iOS from back then starts on your screen, with its Home screen, its apps, its Settings and its Safari.

It is not a theme or a remake. The original system runs on an emulated iPhone, from iPhone OS 1.0 of 2007 to iOS 11.

![The app: your devices, the versions to choose from, and the settings](docs/app.png)

## What you can run

| Device | Versions |
| --- | --- |
| iPhone (the first one) | iPhone OS 1.0 to 3.1.3 |
| iPhone 3G | iPhone OS 2.0 to iOS 4.2.1 |
| iPhone 3GS | iPhone OS 3.0 to iOS 6.1.6 |
| iPhone 4 | iOS 4.0 to 7.1.2 |
| iPhone 4S | iOS 6.1.3 |
| iPhone 5 | iOS 8.0, 8.2, 8.4.1, 9.0, 9.1, 9.2.1, 9.3.5 and 10.3.4 |
| iPhone 5s | iOS 11.4.1 |
| iPad (needs an iPad) | iPadOS 3.2 to 5.1.1 |

Each one is a device of its own, with its own apps, settings and storage, and stays as you left it.

## What works

- **Touch, Home button, volume, power and sound**, with haptics for the Home button
- **Internet over Wi-Fi.** Secure connections work with the certificates of today, and Safari shows modern pages that it couldn't open any more
- **Cydia** on almost every version, also on iOS 11
- **Your own apps**, from `.ipa` files that aren't encrypted, and a **file editor** for the device's file system
- **Your iPhone's camera, battery level and charger**, seen by the emulated device
- **A simulated cellular network** in the status bar, with the name and the bars that you choose. It can't make calls
- **Performance, Balanced or Quality**, depending on what matters to you

## What you need

- An iPhone or iPad with iOS 17 or later, and a way to install an unsigned `.ipa`, for example SideStore
- **JIT**, without which emulating is far too slow. iOS gives it only to apps with a debugger attached, so the app has an enabler built in (iOS 17.4 or later); StikDebug and SideStore work too. [How to turn it on](docs/HOW-IT-WORKS.md#enabling-jit)
- Free storage: from about 1 GB for the first versions to 9 GB for the newest

## Getting started

1. Install the `.ipa` and keep its app extensions if your tool asks.
2. Open **JIT** on the Home page and turn it on. It stays on until you close the app.
3. Go to **iOS Versions**, choose one, and tap **Get**. The app downloads it from Apple and sets the device up.
4. Tap **Start**.

## Good to know

- Newer versions need more from your iPhone. iPhone OS 1 to iOS 6 run best; iOS 7 to 10 are noticeably slower. iOS 11 draws with your iPhone's graphics chip.
- Some things can't work: calls and messages, Siri, Touch ID, and signing in to the App Store on old versions.
- The app contains no Apple software. It gets each version from Apple's servers, or from a file that you give it.
- Most versions were tested on a computer, and only some on a real iPhone. If something is off, the list of [known limitations](docs/HOW-IT-WORKS.md#current-limitations) may explain it.

## Behind it

The app stands on the work of others: [QEMU](https://www.qemu.org), [devos50's qemu-ios](https://github.com/devos50/qemu-ios), [Light Touch](https://github.com/samhenrigold/LightTouchMac) by Sam Henri Gold, [ios-sweet](https://github.com/asoft-ios/ios-sweet) for 64-bit iOS, [StikJIT](https://github.com/StikDebug/StikJIT) with [idevice](https://github.com/jkcoxson/idevice) for JIT, and [ANGLE](https://chromium.googlesource.com/angle/angle) for graphics. [How iOS QEMU works](docs/HOW-IT-WORKS.md) explains all of it, and how to build the app.

Made with the help of Claude.

This project has nothing to do with Apple. iPhone, iPad and iOS are Apple's trademarks.
