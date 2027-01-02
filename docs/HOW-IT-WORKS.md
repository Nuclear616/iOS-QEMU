# How iOS QEMU works

The details behind the app, for those who want to build it or change it. What it is and how to use it is in the [README](../README.md).

## Overview

The iOS workflow builds two ARM system emulators and puts them into an unsigned IPA. The app gets the firmware files, sets devices up, and starts and stops them.

The app gets 256 MB of memory for the code that the emulators generate, or 128 MB if iOS leaves it little memory, and all of them use it, one after the other. On iOS 26 and later, the debugger has to prepare it, which the app asks for through StikJIT's universal breakpoint protocol (`Sources/JIT.c`). The guest has been seen running to its home screen and into Safari on an iPhone; everything else has been tested with the headless Linux build.

## Enabling JIT

The emulators need JIT, which iOS only allows to apps that a debugger has attached to. The app has to be installed in a way that preserves `get-task-allow`, for example with SideStore. The gear next to **JIT** on the Home page chooses who does it.

**Built in** needs iOS 17.4 or later:

1. When you install the app, keep its app extensions if the tool asks.
2. Pair the device, once. On iOS 27 and later, tap **Pair this iPhone**, go to Settings → Privacy & Security → Developer Mode, tap **Pair with iOS QEMU**, and enter the code. Before iOS 27, choose a remote pairing file (RPPairing), as StikDebug uses it, or make one on a computer with [idevice_pair](https://github.com/jkcoxson/idevice_pair).
3. Turn on [LocalDevVPN](https://apps.apple.com/app/localdevvpn/id6755608044), which lets apps reach the device that they run on.
4. Tap **Enable**. The first time, this downloads Apple's developer files from [doronz88/DeveloperDiskImage](https://github.com/doronz88/DeveloperDiskImage) and installs them, which lasts until the device restarts.

LocalDevVPN does not lead back to the device over cellular data, only over Wi-Fi or without any network. So without Wi-Fi, turn LocalDevVPN on, tap **Enable**, and turn Airplane Mode on when the app asks for it. It then enables JIT by itself, and you can turn Airplane Mode off again. The first time after a restart of the device may need Wi-Fi, as Apple's files have to be installed again.

**StikDebug** is a separate app, which **Enable** opens with the **universal** script. Return to this app right away. SideStore's own JIT option works too.

Either way, the app gets the memory for its code as soon as it sees the debugger. After that, JIT is on until the app gets closed, so it can set up and start as many devices as you like.

A process stands still while a debugger attaches to it, so an app cannot do this for itself. That is why the built-in way has a second process, the app extension in `JITHelper`. It contains [StikJIT](https://github.com/StikDebug/StikJIT) (MPL 2.0) with [idevice](https://github.com/jkcoxson/idevice) (MIT). `Sources/BuiltInJIT.swift` starts it with the ID of the app's process and the pairing file, and `Sources/PairingHost.m` pairs the device. If it does not work, `StikJIT/log.txt` in the app's folder in Files says what happened. The pairing file next to it is secret.

## Display and input

While the guest runs, the app shows its 320×480 screen with touch, a Home button, and power, volume and pause controls. Locking, unlocking and waking up from the guest's own sleep work, and the guest clock follows the host.

Stopping the iPad, the iPhone 4, 4S and 5 and the 64-bit iPhones lets them turn themselves off first, with the power button and the slider or through their helper, which can take a minute. Stopping them once more cuts their power, as closing the app does. iOS 7 then reads old memory out of the parts of files that it had no time to write, and Cydia crashes on that. So the app checks Cydia's files before such a device starts again.

`engine/ios-bridge.c` connects QEMU to `Sources/QEMUDisplayView.swift`, and `engine/patches` holds the changes to QEMU itself. `engine/test/run-headless.sh` boots your firmware on Linux through the same bridge, plays a script from `engine/test/scenarios` and saves screenshots.

## Storage

The iPod has 7.9 GB, of which about 7.4 GB are free. The file system in the usual images is only 500 MB in size, so it grows to that size at the first boot. This does not take up space on the host until the guest uses it.

What the guest saves goes to `changes.bin` in the folder of the NAND image and is there again after a restart, even if iOS killed the app. As on a real device, the guest writes its files out about every 30 seconds, so the latest changes can be missing then. The image itself is never modified. The trash button next to the version can erase that file only.

`engine/patches/0010-ipod-touch-keep-nand-changes.patch` does this, and explains why it saves logical pages instead of the contents of the flash chips.

## Firmware files

The app does not contain firmware. **Get** gets the firmware of the iPhones and iPads from Apple, see below. The three images of iPhone OS 2.1.1 came from the [release of the qemu-ios project](https://github.com/devos50/qemu-ios/releases/tag/n72ap_v1). Images that are already there are kept.

## Starting another device

QEMU cannot be initialized twice, as it never releases all that it has. So both emulators are frameworks, and the app loads another copy of one for every device that it starts after the first (`Sources/EngineLibrary.c`). A copy has variables of its own. A stopped device gives the memory of the guest back, but 30 to 60 MB stay in use until the app gets closed.

## Devices and versions

The app has two emulators. The first runs only iPhone OS 2.1.1 for the iPod touch 2G, with Cydia, 8 GB and current certificates. Much of this file is about that one. The app does not offer the iPod touches any more, but those that someone already has still work, and stay on the Home page until they get deleted. The other is [the emulator](https://github.com/samhenrigold/qemu-ios) of [Light Touch](https://github.com/samhenrigold/LightTouchMac) by Sam Henri Gold. It runs everything else on the **iOS Versions** page: from the first iPhone with iPhone OS 1.0 to 3.1.3 (all but 2.0.2) and the iPhone 3G with 2.0 to 4.2.1 to the iPhone 3GS, the iPhone 4, the iPad with all versions from 3.2 to 5.1.1, and 6.1.3 and 7.1.2 (see below), iOS 6.1.3 on the iPhone 4S, and iOS 8.0, 8.2, 8.4.1, 9.0, 9.1, 9.2.1, 9.3.5 and 10.3.4 on the iPhone 5. iOS 11.4.1 and 16.7.16 have a third one, see below.

**Get** downloads the firmware from Apple, checks it, and turns it into a device on the iPhone itself, with Light Touch's converter. Where Apple does not offer a version, **Open** takes the file from you. Versions from 4.0 start once during that, to create the keys for their data, so they need JIT then. An iPhone runs all devices but the iPad, which needs an iPad.

| Where | What |
| --- | --- |
| `engine/lighttouch/build.sh`, `patches` | Builds the emulator as a framework that the app loads when it needs it |
| `engine/lighttouch/guest-gl.sh`, `.github/workflows/build-angle.yml` | iOS 7 draws with OpenGL ES: the library in the guest that hands its calls to the emulator, and [ANGLE](https://chromium.googlesource.com/angle/angle), which draws them with Metal |
| `engine/lighttouch/prepare-converter.sh`, `converter-patches` | What makes Light Touch's converter run on iOS |
| `engine/lighttouch/guest-tools.sh`, `guest` | Builds the small programs that run inside the devices |
| `Sources/LightTouchDevices.swift` | Sets devices up and puts the arguments for the emulator together |
| `engine/lighttouch/test` | Runs that same file on Linux |
| `guest/make-zone-places.py` | Makes the list of the main cities of the time zones. The emulated GPS receiver says that it is in the one of this iPhone, as iOS sets the clock by it |
| `guest/make-catalog.py`, `guest/make-device-list.py` | Make the app's catalogs from Light Touch's, and `guest/more-firmware.json` for the iPhone 3G, the iPhone 4S and iOS 8 to 10 |

Versions marked **TESTED** were set up and started that way on Linux. Light Touch runs the others marked **NEW**, but nobody tried them with this app.

## The iPad with iPadOS 6.1.3 and 7.1.2

Apple stopped at 5.1.1 for the first iPad. Its chip, the A4, is also in the iPhone 4, which got iOS 6 and 7, and the iPad 2 has the system for its screen. So the app puts a firmware together from Apple's own files:

- The system (apps, settings, everything on the disk) is the iPad 2's.
- The kernel and the disk that sets a device up are the iPhone 4's with the same build number.
- The device tree, the list of a device's parts that the kernel reads, and the logo are the iPad's own, from 5.1.1. The kernel of iOS 6 and 7 expects more in that list, so the nodes and values that it needs come from the iPhone 4's tree of the same build (`Stitched/StitchedFirmware.swift` in the converter).

**Get** downloads the iPad 2's firmware, and of the other two only the 17 MB that it needs: it asks Apple's server for those parts of the files (`Sources/FirmwareParts.swift`). A file that you **Open** has to be the iPad 2's.

Then the system needs a few things for the older iPad (`SystemEdits/IPad2System.swift`): a file for the touch chip, names for the Wi-Fi chip's files, on iOS 6 a list of what this iPad can do, without cameras, and small changes in Apple's libraries. On iOS 6, the motion library gets told that the iPad is like the iPad 2. iOS 7 asks the device tree who it runs on, and does not turn the picture on a device that it does not know, so the tree has the iPad 2's number there. It then turns the picture without a gyroscope, which the first iPad has none of, and Control Center opens without the touch chip marking the screen's edge.

## The iPhone 5s with iOS 11.4.1 and 12.5.8

This one works in another way. Nobody has an emulator of the iPhone 5s that shows iOS's interface, so iOS 11.4.1 runs on QEMU's own `virt` machine with four 64-bit processors, and on another kernel: XNU as Apple published it, with the changes of [ios-sweet](https://github.com/asoft-ios/ios-sweet) and those in `engine/ios64/kernel-patches` for iOS 11. The system itself is Apple's, from the firmware that the app downloads.

| Where | What |
| --- | --- |
| `.github/workflows/build-ios16-kernel.yml`, `engine/ios64/kernel-patches` | Builds the kernel, with drivers for QEMU's display, touch screen, battery and network. iOS sees the network as Wi-Fi |
| `engine/ios64/disk` | Turns the firmware's APFS image into an HFS+ disk with the changes that this needs, on the iPhone itself |
| `engine/ios64/ios11` | The device tree, and the few places that change in iOS's libraries |
| `engine/ios64/gl` | The library that hands OpenGL ES to the emulator, which draws with ANGLE and Metal |
| `engine/ios64/sound` | The driver for sound in iOS |
| `engine/ios64/engine-patches` | What the emulator needs for that. It is a second build of the same source, for 64-bit devices |
| `.github/workflows/build-ios64-tools.yml` | The base tools for Cydia, with [Procursus](https://github.com/ProcursusTeam/Procursus)'s recipes |
| `Sources/VirtualPhone.swift`, `Sources/PhoneStart.swift` | Set the device up, start it, and press its Home button until the lock screen appears, as iOS leaves the display off after a start |
| `engine/ios64/test` | Runs `VirtualPhone.swift` on Linux |

Its sound goes through an own driver in iOS's `mediaserverd` (`engine/ios64/sound`). The kernel puts it on the disk at each start, together with the time zone and the settings of the cellular network for the status bar (`Sources/StartFiles.swift`, `engine/ios64/kernel-patches/0218-files-from-the-start.patch`), so devices that were set up before have it too. On iOS 13 and later, which run as an iPhone SE, Apple's VirtualAudio plug-in looks for the parts of that phone's sound chip, and refuses the whole device when one is missing. So the driver also names a choice of microphones, a stream with a copy of what the speaker plays, and the switch that shows that stream. Without the switch, iOS makes a second copy by itself and then finds one stream too many. It has no microphone, camera, Bluetooth or Touch ID, and the data on its disk isn't encrypted. iOS 16 also drops every route to the speaker when there is no input named "Hawking" next to it, so the driver has a silent one, and its plug-in gets a link to the tunings of the iPhone 8, the only ones that version has.

A start of 64-bit iOS should have no time in it where everything waits for a part that isn't there. `backboardd` used to look for the driver of the graphics chip for 30 seconds before it opened the display, and that of iOS 16 for a sensor of light for 5 more, so the kernel has services of these names that do nothing (`engine/ios64/kernel-patches/0228-no-waiting-for-missing-parts.patch`). iOS 11 gets no sensor, as it ends with one. `mount` of iOS 15 and 16 asked for Apple's disk 24 times, a second apart; the app takes the sleep out of it before a start (`VirtualPhone.mountWithoutWaiting`). From iOS 13 on, services that only look for work to do in the background stay off (`VirtualPhone.disabled`). The list differs, as `configd` of iOS 13 ends again and again without `symptomsd`.

**iOS 12.5.8** runs in the same way and on the same kernel, which is told by the boot argument `old_userland` for which of the two it runs (`0221-programs-of-ios12.patch`). It has its own `engine/ios64/ios12/changes.bin`, and a step of its first start is left out that would ask the App Store for Apple's own apps, as the set-up has put them into their place already.

**iOS 13.7** is for the first iPhone SE, which has the same screen and could run iOS 13 to 15. What it needs beyond iOS 12 is in `0225-programs-of-ios13.patch`, `engine/ios64/ios13` and `prepareOld`:

- Its `mount` takes the list of volumes from the device tree, so the tree has one, without volumes: there is only the disk that it started from.
- Apple signed the list of its services, `mrm.plist`, so the set-up leaves it as it is and turns services off with launchd's own `disabled.plist`. The program that hands the list to launchd checks that signature, and then asks a part of Apple's kernel whether it trusts it, which isn't there. This one question is left out; for the other versions, Apple's boot argument `launchd_unsecure_cache` does the same.
- Without a new service in that list, the script for Sileo takes the place of `DumpPanic`, which writes down what the kernel said before a crash.
- The wallpapers are HEIC pictures, as in iOS 16, and become PNGs. iOS would store them as ASTC textures and change their brightness with Metal, so two places in its libraries keep them as plain pixels.
- CoreAnimation has its part for OpenGL ES, but draws on the processor unless `CA_ENABLE_OGL` is set, and only takes an ES 3 context. `engine/ios64/ios11/make-changes.py` changes where it looks at that, and the library in `engine/ios64/gl` gives backboardd such a context. It also copies pictures of the format ABGR8 now, as small symbols are. iOS 14 has the same.
- The services that iOS 16 goes without are off, too. `mobileassetd` asked for its lists again without a pause, which kept three processors busy. A device that an earlier version of the app set up gets new changes to the libraries before its next start (`i64_renew_cache()` in `engine/ios64/disk/signature.c`).

**iOS 14.8** is for the same phone (`0226-programs-of-ios14.patch`, `engine/ios64/ios14`). Its list of services is an ordinary file, so the set-up changes it as for iOS 16. Two folders are there for what `mount` wants to have in `/private/preboot` and `/private/var/hardware`, and the device tree has the name of the chip, which CoreVideo compares. Apple's service for Bluetooth stays on, as `mediaserverd` and others ask for it without a pause when it is missing.

**iOS 15.8.8**, for the same phone as well, is the newest version of Apple for it (`0227-programs-of-ios15.patch`, `engine/ios64/ios15`). It is between 14 and 16: it starts like iOS 14, while its libraries are in a shared cache of many files and its services mostly those of iOS 16. CoreAnimation still draws with OpenGL ES when there is no Metal, so less changes in it than in iOS 16. Its first start takes several minutes, as it makes the folders of all apps.

All 64-bit devices have a disk of 64 GB, in a file with holes, so that only what is stored takes space. Devices from earlier versions of the app had 8 to 32 GB. `engine/ios64/disk/grow.c` makes their volume larger before the next start, without touching a file. When the device restarts itself, the emulator ends and says so (`0020-ios-app-tell-when-the-device-wants-to-start-again.patch`), and the app starts it again.

The App Store has no content. This was tried on iOS 12, in a closed network that plays back Apple's own answers: the app opens and shows its tabs, as Apple still has the store's program for iOS 12, but each tab says "Cannot Connect to App Store". What they show needs a guest's token. The device asks for it without a signature, and Apple's server answers such a request with 401, `verificationFailure`. The signature would have to come from FairPlay. Its service, `fairplayd.H2`, is among those that the set-up turns off: it ends right after its start, again and again, and while it does, the store only shows that it is loading. FairPlay is Apple's copy protection, so this project does not take it apart, imitate it, or get a token in another way.

## The iPhone SE with iOS 16.6

Apple has no iOS 16 for the first iPhone SE. As [iphonese-ios16](https://github.com/pwnerblu/iphonese-ios16) shows, that of the iPhone 8 fits with a few changes. The app gets the iPhone 8's firmware of 16.6, and with its own kernel it needs no more than the wallpapers and the memory limits for the small phone (`fitScreen`). The small screen is less to draw. Versions before 0.28 had an iPhone 8 with iOS 16.7.16. Who has that one keeps it.

It works like iOS 11, on the same kernel and machine (`prepare16` in `Sources/VirtualPhone.swift`). What is different:

- Parts of the system come in images of their own, the cryptexes, which the set-up puts into the same disk.
- The libraries are in a shared cache of many files. `engine/ios64/ios16/changes.bin` has the places that change in them, with the page hashes made again on the phone: iOS 16 draws with Metal alone, so CoreAnimation gets its OpenGL ES part back, with the library of `engine/ios64/gl`.
- That part has no code for the color matrices of text on blurred backgrounds, and leaves such text out. `Sources/PlainStyles.swift` turns them into plain colors.
- Its wallpapers consist of HEIC pictures, which a phone decodes with a part of its chip that the emulated one doesn't have. The set-up turns them into PNGs (`PlainPictures`).
- What needs Metal itself doesn't work.
- It asks more of the processor than any other version, so services without a use here are left out, and unless Settings → Performance is set to Quality, there are no widgets and fewer see-through backgrounds and animations. One thread of the emulator does all drawing, so that the other processors go on meanwhile (`0007-ios64-one-thread-draws.patch`).
- Packages for “rootless” jailbreaks install, see [Cydia](#cydia).

## Files and apps

The folder button next to a device, and the one above the screen of a running iPhone 4S or 5, open the page with its apps and its file system. Files and folders can be opened, changed, added, saved to this iPhone, renamed and deleted, and their permissions changed. The same page installs apps from `.ipa` files and removes them again.

The devices up to the iPhone 4 and the iPad have to be shut down for that, as the app then changes their disk itself (`Sources/DiskAccess.swift`, and the converter's own code for the file system). The iPhone 4S and 5 encrypt their data, so they have to run, and a small program in them does the work (`Sources/GuestAgent.swift`, `engine/lighttouch/guest`), so an iPhone 5 that was set up before version 0.16 has to be set up again.

The 64-bit iPhones have to be shut down as well, and only their files can be changed, as their apps need more than a copy (`Sources/DiskAccess.swift`).

**Share the Log** on the same page hands on what a device wrote since its last start (`console.log` in its folder). On 64-bit devices that includes which app closed, and where.

Apps have to fit the device: they name the oldest version that they run on, and the app says so if the device is older. iPhone OS 1 only takes apps that were made for it. iPhone OS 2 opens an app that the store did not sign only from the folder of the system's own apps, so it goes there. Apps that are still encrypted, as the App Store delivers them, are refused. Opening an imported app was tried on 2.2.1, 3.1.3, 4.2.1, 5.1.1, 6.1.3, 8.4.1 and 10.3.4. `test/app` builds the app for these tests, and `.github/workflows/test-app.yml` also [one by somebody else](https://github.com/ios6-apps/ios6-redditreader), which reads Reddit on iOS 6.

## Cydia

**Settings → Install Cydia** is on by default. Light Touch's emulator gets it while a version is set up: Cydia 1.1.30 from iPhone OS 2 on, with Substrate from 3 to 6, and Cydia 1.0.2473 on iPhone OS 1. The app downloads the first from the repository of [Legacy iOS Kit](https://github.com/LukeZGD/Legacy-iOS-Kit), and checks the SHA-1 hashes. The one for iPhone OS 1 is in the app: `guest/make-cydia.py --version-1` packs it from Saurik's packages with the hashes in `guest/cydia-1-packages.txt`, as he last made them for that version. His server still has 180 packages for it. On the iPod touch 2G, Substrate does not start again after a restart, because iOS 4.2.1 then hangs at the Apple logo.

iOS 7 to 9 can't write to their system volume while they run. There, a script takes the place of `dpkg` and keeps what Cydia asks for. The next time that you start the device, the app first starts it from Apple's restore disk, which can write to that volume, and lets the real `dpkg` finish (`engine/lighttouch/guest/it_packages.c`). iOS 10 has no Cydia, as it only loads libraries that Apple has signed.

iOS 11 gets Cydia 1.1.30, the last one, which has 64-bit code. The tools under it in Saurik's repository are 32-bit, which these can't run, so the app brings its own: `.github/workflows/build-ios64-tools.yml` builds `dpkg`, `bash` and the others from their sources, and `guest/apt-methods.m` takes the place of APT's helpers for downloads and signatures. `guest/make-cydia.py --64-bit` puts them together. Packages install as on a real device, but only those with 64-bit code work, and there are no tweaks.

From iOS 12 on, Sileo takes its place. `guest/make-sileo.py` packs it with the packages of [Procursus](https://github.com/ProcursusTeam/Procursus) that it needs, both as their makers build them. On iOS 12, their files are in the usual places. On iOS 16, they are in `/var/jb`, as on “rootless” jailbreaks. A script lets Procursus set itself up on the first start, and starts the services of packages on each. 

Tweaks work on iOS 7 to 9, too. A jailbreak gets Substrate into `launchd`, and from there into every program. Here, SpringBoard and Apple's apps have one more library to load, and Substrate's own loader and safe mode do the rest. Only its library with the hooks is another one (`engine/lighttouch/guest/substrate.c`): the original writes over the code of functions, after which iOS takes the process for a damaged one that may do nothing, and SpringBoard does not start. This one changes the tables of Objective-C's methods and the pointers that libraries have to functions of others, and no code. So it can't hook calls within one library. Its files are in `/usr/lib/substrate`, with links from `/Library`, since apps in a sandbox may not read the latter. WinterBoard with a theme was tried on iOS 7.1.2 and 9.3.5. An iPhone 4 that was set up before gets this before its next start. The iPhone 4S and 5 encrypt their disks, so they have to be set up again.

On iOS 12 and later, `.github/workflows/build-tweaks.yml` builds [ElleKit](https://github.com/tealbathingsuit/ellekit), which has Substrate's functions, and [PreferenceLoader](https://github.com/dhinakg/PreferenceLoader), and both are in the package database under Sileo. On a real device, ElleKit gets into launchd and from there into every program. Here, SpringBoard and Apple's apps have one more library to load, `TweakInject.dylib` (`Sources/Tweaks.swift`), and start as usual without it. Hooks of Objective-C methods and of C functions were tried. Tweaks for background services don't load, as only the apps have that library, and on iOS 15 and 16 also `installd`, which installs apps. Devices that were set up before get all of this before their next start.

On every version, [AppSync Unified](https://github.com/akemin-dayo/AppSync) lets iOS install apps that Apple hasn't signed. On the 64-bit iPhones (iOS 11 to 16) it and its `appinst` come from `.github/workflows/build-appsync.yml` and are in the package database next to Sileo or Cydia (`guest/make-sileo.py` for iOS 12 to 16, `guest/make-cydia.py` for iOS 11). The app puts an `.ipa` into `/var/mobile/Install`, and the script that runs at each start of iOS hands it to `appinst`. An app without any signature has no identifier of its own in it, which `installd` wants to see. The script then signs it on the device with `ldid`, as is usual on jailbroken ones, and tries again. What iOS said stays next to the file when it doesn't work.

On the 32-bit iPhones (iPhone 2G from iPhone OS 2 on, 3G, 3GS, 4, 4S and 5), the converter injects Light Touch's own AppSync into the firmware's installation service (`libappsync.dylib`, a slice for each chip, built in `engine/lighttouch/guest-tools.sh`). There the catalog's `appsync` option turns it on (`guest/make-catalog.py`).

AppSync checks out on all of them: it accepts an unsigned app's signature where iOS would refuse it. On the 64-bit iPhones the install then still stops at `installd`, which stages the app in `/var/installd` and wants to set its data-protection class there; the emulator's one read-write volume has no content protection, so that step fails ("Operation not supported"). The 32-bit iPhone 4S and 5 set their data protection up (`it_keybag`), so the install finishes there. Making the 64-bit volume carry content protection is still to do.

The iPhone 5, the iPhone 4S, the iPhone 4 and the iPod touch 4G use the cameras of the iPhone that the app runs on, while a camera app is open in them (`Sources/GuestCamera.swift`, `engine/lighttouch/patches/0010-cameras-show-what-the-host-sees.patch`). Without permission for the camera, they see a test picture. Photos were tried with both cameras of the iPhone 5 and the iPhone 4, videos were not. The small preview of the last photo stays black on the iPhone 4.

**Settings → Start with “Hello”** shows Apple's setup assistant on devices with iOS 5 or later that you get from then on. It is off by default, and they start at the Home screen.

The rest of this section is about iPhone OS 2.1.1. There, it puts Cydia 1.1.27 and what it needs on the iPod the next time that it starts. The home screen can restart once after that, while Cydia finishes installing itself. Unsigned programs run, since the images already turn off the signature checks of the kernel.

`guest/make-cydia.py` packs this when the app gets built, from Saurik's own packages with the hashes in `guest/cydia-packages.txt`. It changes two places in Cydia, which otherwise quits at once on iPhone OS 2 and after the emulator was closed at a bad time. It also skips the step that moves folders to another partition, keeps APT's cache in a folder which the iPod empties when it starts, and gives this Cydia a version above all others, as a complete upgrade would otherwise replace it with one that quits at once. Where that already happened, starting the iPod with a new version of the app repairs it, and keeps the other packages.

## Battery

A device shows the battery of the iPhone that the app runs on: how full it is, and whether it is plugged in (`Sources/GuestPower.swift`, `engine/lighttouch/patches/0018-machines-follow-the-hosts-battery.patch`). Plugging the iPhone in brings the emulated one the charging sound and lock screen. As the real ones, an unplugged device sleeps soon after it was locked, and the home button wakes it. It then takes 10 to 40 seconds until it is in the network again. While a device starts, it always counts as plugged in, as it would otherwise fall asleep before its lock screen appears. Below 5 percent it still shows 5, so that it does not turn itself off.

The converter told the first two iPhones to hide the charger, since their cable was always plugged in. A device from before version 0.19 gets that changed when it starts for the first time.

## The look of the app

All pages are made of the same few parts (`Sources/ClassicStyle.swift`): a page with a bar, groups of rows, switches and buttons. `Sources/Theme.swift` has the colors of each theme, and in which of four styles the parts are drawn: glossy as in iOS 6, flat as in iOS 7, rounded as in iOS 18, or of glass as in iOS 26. The glass is that of iOS 26 itself, and a frosted one before. Another color, background, font, icons in lists and an icon of the app can be chosen in Settings → Theme → Customize (`Sources/ThemePage.swift`). The glossy themes get all their shades from that one color. `icons/make-icons.py` draws the other icons.

## Internet

The guest sees an open Wi-Fi network named **QEMU**, which shares the connection of the device through QEMU's user networking. Choose it once in the guest's Settings → Wi-Fi. The guest can open connections, but nothing can connect to it from outside.

The devices of Light Touch's emulator know that network from when they are set up, and trust the certificate authority of the app. `engine/lighttouch/patches/0005-net-make-the-secure-connections-of-the-guest.patch` makes their secure connections in the same way.

`engine/patches/0009-ipod-touch-emulate-the-wi-fi-chip.patch` emulates the BCM4325 chip for Apple's own driver.

Secure connections work with current certificates, although iPhone OS 2.1.1 only knows TLS 1.0 and SHA-1. The emulator ends the guest's connections to the HTTPS, SMTPS, IMAPS and POP3S ports itself, and connects to the actual server with up to TLS 1.3 (`engine/modern-tls`, with Mbed TLS 3.6). It checks that server's certificate against Mozilla's root certificates of the day that the app was built, and shows the guest a certificate from an authority that it created for this guest only. Its key stays in the app. If the server's certificate is not valid, the guest warns about it as usual. Connections to a bare address, and those that become secure later (STARTTLS), do not get this. An app that brings a TLS library and certificates of its own talks to its server directly: the emulator recognizes most of them by their first message, and the others when they refuse the certificate, so that their second try works.

Old Safari cannot read the pages of today, and Google does not answer it any more. So the app opens each page that Safari asks for in a hidden browser of this iPhone (`Sources/Pages`), and sends Safari pictures of it, with links, buttons and fields where the page has them. What is typed or tapped there is done in the hidden page. Videos, selecting text, and areas that scroll inside of a page do not work this way. **Use it directly** at the end of a page opens the page itself in front of the emulator, and **Original page** shows the website without all of this. **Settings → Modern web pages in Safari** turns it off.

Common firmware images have the DNS service turned off, so the app turns it back on with the files in `guest/services`. Those also keep the home screen from drawing with the graphics chip, which is not emulated and made it freeze when an app opened. `engine/patches/0012-ipod-touch-names-and-https.patch` contains both the installer for those files and the secure connections.

## Build workflow

The **Build IPA with iOS QEMU Runtime** workflow compiles the two emulators and their iOS dependencies, puts them into the app as frameworks, and packages an unsigned IPA. **Test the app in the simulator** builds the same pages for the simulator, with `test/ui` in place of the emulators, tries them and takes pictures of them. It also starts the JIT helper there, with a debugger that only pretends.

## Current limitations

- Most versions were tested with the headless Linux build, and only some of them on a real iPhone.
- The first iPhone and the iPhone 3G switch their processor off about a minute after the display, as the real ones do (from iPhone OS 2 on). The Home button wakes them, but an alarm does not yet.
- Ringtones and music are silent on these two, as the chip that decodes them is not emulated. The sounds of the system play.
- iPhone OS 2.0.2 is missing on them. Nobody has published the keys of its files.
- iPhones 5s that were set up before version 0.23 miss some of Apple's apps, like Weather and Maps, until they are set up again.
- iOS 16 is slower than iOS 11, above all in the first minutes after a start. The wallpaper stays black for a minute or two if the Home button is pressed as soon as the lock screen appears. Wallet stays empty, as it waits for the chip of Apple Pay, Fitness shows a black page, and the apps of Apple's services need an Apple ID, with which signing in was not tried.
- Maps closes on iOS 11 and 12, as it draws with Metal alone. With the network switched off in the Settings of iOS 12 or 16, the status bar still shows the symbol for Wi-Fi.
- The first start of iOS 12 takes several minutes, with a bar below the Apple logo.
- iPhone OS 1.1.4 sometimes stops at the Apple logo if the iPhone is busy at that moment. Starting it again helps.
- Devices from before version 0.7 of the app have to be set up again for Cydia and the current certificates, and those with iOS 7 from before 0.23 or iOS 9 from before 0.10.1 for the packages of Cydia. The app adds Cydia's sources to those with iOS 7 by itself, but a package can't be installed there.
- iOS 7 is new and only 7.1.2 has been tested. Its first start takes a few minutes, and it reacts slowly for the first two or three minutes after every start, while it does its own work in the background. Its Bluetooth is off.
- The status bar still says iPod or iPad instead of QEMU on iPhone OS 2.1.1, and on those devices from iOS 4.2.
- The iPhone 4S has iOS 6.1.3 only, without Cydia, and is experimental. Setting it up downloads 0.8 GB and starts it twice, as for the iPhone 5.
- The iPhone 5 has iOS 8.0, 8.2, 8.4.1, 9 and 10.3.4, and is experimental. Setting it up downloads 1.7 GB, or 2 GB for iOS 10, needs about 9 GB of free space, and starts it twice, which can take half an hour. 9.3.5 is the last iOS 9 that Apple made for it.
- The NAND target is 8 GiB raw capacity; usable guest space is lower after firmware and reserved blocks.

Firmware and device dumps should be supplied by the user and handled in accordance with applicable law.

## Upstream

- QEMU source: https://github.com/devos50/qemu-ios
- Branch: `ipod_touch_2g`
- Light Touch: https://github.com/samhenrigold/LightTouchMac and https://github.com/samhenrigold/qemu-ios, under the GPL. The workflows name the versions that the app uses.
- The upstream source and licenses are included in the engine build source.

