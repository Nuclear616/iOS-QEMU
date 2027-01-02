#!/usr/bin/env python3
"""Packs Sileo and the tools it needs, for iOS 12 to 16. The app puts them on the disk of a new device.

Usage: make-sileo.py <version of iOS> <directory for downloads> <directory with what loads tweaks> <output.tar.gz>
                     <directory with AppSync Unified>

Both come from their projects and stay as they are: the base system of Procursus for that version, and Sileo. For iOS 15
and 16, all their files are in /var/jb. For iOS 12 to 14, they are in the same places as those of the system. /etc/apt in there tells
Sileo where to look for more packages.

What this adds is what an installer for a real device does: Sileo is in the package database, and a script runs on each
start. The first time, it lets Procursus set itself up. Then it starts the services of the packages.

ElleKit and PreferenceLoader come from .github/workflows/build-tweaks.yml, and are in the package database as well. ElleKit's own
loader isn't there, as it would change launchd. The app has the programs of iOS load usr/lib/TweakInject.dylib instead.

AppSync Unified, which lets iOS install apps that Apple hasn't signed, and its command appinst come from
.github/workflows/build-appsync.yml. On each start, the script installs the IPA files that the app has put in /var/mobile/Install.
"""
import gzip
import hashlib
import io
import os
import subprocess
import sys
import tarfile

PROCURSUS = "https://apt.procurs.us/"
BASE = {
    12: (PROCURSUS + "bootstraps/iphoneos-arm64/1500/bootstrap-iphoneos-arm.tar.zst",
         "89a5083994a7c3d36fb75c650acdc660f280970f4edff63350124e0628d42d84"),
    13: (PROCURSUS + "bootstraps/iphoneos-arm64/1600/bootstrap-iphoneos-arm.tar.zst",
         "f3e6f57660fc7da8f6987b5c1c9db5c4a237d8957e70f544b90ef5c206fa81a8"),
    14: (PROCURSUS + "bootstraps/iphoneos-arm64/1700/bootstrap-iphoneos-arm.tar.zst",
         "8913a49e2b27c433ede53a3f807f7d33d295b867f009134ff04a56dcc79a351b"),
    15: (PROCURSUS + "bootstraps/1800/bootstrap-iphoneos-arm64.tar.zst",
         "a99b39bb0344ee3b42bb961325038dceae7daaec500976f3b822cf36cccf020a"),
    16: (PROCURSUS + "bootstraps/1900/bootstrap-iphoneos-arm64.tar.zst",
         "8354c3aa1ecdad8ebc47d9a76dfca6f830a2b757278068bd33b98bf1d638a9cb"),
}
SILEO = {
    12: (PROCURSUS + "pool/main/iphoneos-arm64/1500/sileo/org.coolstar.sileo_2.5.1_iphoneos-arm.deb",
         "85f4d93ce78d2a84b776abf91adcbdac41746e751aa3506daaceddabfbf38599"),
    13: (PROCURSUS + "pool/main/iphoneos-arm64/1600/sileo/org.coolstar.sileo_2.5.1_iphoneos-arm.deb",
         "85f4d93ce78d2a84b776abf91adcbdac41746e751aa3506daaceddabfbf38599"),
    14: (PROCURSUS + "pool/main/iphoneos-arm64/1700/sileo/org.coolstar.sileo_2.5.1_iphoneos-arm.deb",
         "85f4d93ce78d2a84b776abf91adcbdac41746e751aa3506daaceddabfbf38599"),
    15: ("https://repo.getsileo.app/pool/org.coolstar.sileo_2.5.1_iphoneos-arm64.deb",
         "8e3c90e5a7d32f4ca207a0ac30d3cfa8a13dca86a2b4e11cb3f9e5c68d7bc97a"),
    16: ("https://repo.getsileo.app/pool/org.coolstar.sileo_2.5.1_iphoneos-arm64.deb",
         "8e3c90e5a7d32f4ca207a0ac30d3cfa8a13dca86a2b4e11cb3f9e5c68d7bc97a"),
}
# For apps whose signature lacks their identifier, or that have none: ldid, what it needs, and two tools for archives
SIGNING = {
    12: (("ldid/ldid_2.1.5-procursus6", "6c7ec4a0d1dd6d09e0cb502496c3ba6d34abbd59e73993a9a5a65c66157a77ef"),
         ("libplist/libplist3_2.2.0+git20220405.db93bae", "7b1b7676f2356fff165581e150b24b260803962d4c855bc7041a213c2bf6f6d1"),
         ("zip_3.0-11", "36735d835693b84d41eb3f63fc0cb82e9f748eca8cbe7213705c029fe5879a33"),
         ("unzip/unzip_6.0-27", "d4ec45277eaa659b347e880723d7c02db44973a58359c6250dd8207ac9f2cc6a")),
    13: (("ldid/ldid_2.1.5-procursus6", "e17f78c7d6a32cb26a8f7f69665272e54502a6e3decc8d369055a6faf07f594a"),
         ("libplist/libplist3_2.2.0+git20220405.db93bae", "cc4196cb93c65087835dd7154cd7dfcf17aec0fe7e4868045928a5a09e46ea34"),
         ("zip_3.0-11", "6ad81265a6e2b16b0b3da24d65ffe7aaf35d1ebfb0be0656a9f85312e48862fc"),
         ("unzip/unzip_6.0-27", "b6e43e26ebc1ff237a18d72c6d56edb72c716b355c26073d56ff2bafa4d54aeb")),
    14: (("ldid/ldid_2.1.5-procursus7", "0ff838697e2916333a48676346aaa5563c95bac809db807ec416cb7393c7761f"),
         ("libplist/libplist3_2.2.0+git20230130.4b50a5a", "6261ff956a1a5944760bc42f6039bce8b55dae2af5722c24a1447d09544f668f"),
         ("zip_3.0-11", "6ad81265a6e2b16b0b3da24d65ffe7aaf35d1ebfb0be0656a9f85312e48862fc"),
         ("unzip/unzip_6.0-28", "229525d6b43bea06664c0cca5833c6aa5983883db53c68788900d7a233ef6a98")),
    15: (("ldid/ldid_2.1.5-procursus7", "a0cced42e3b04c72cd1fb340a3d8197cafa6929f449a5c63e7a18920688833d6"),
         ("libplist/libplist3_2.2.0+git20230130.4b50a5a", "0cefd3bbb8b8fdd4df92f1ce09a137fa39d6496a22a3e252a5a9784ad3ff4f4f"),
         ("zip/zip_3.0-12", "a1ef9c4fab4b750d755ab2975518103e9fa0698d47efcfa945c4b75e206ed38e"),
         ("unzip/unzip_6.0-28", "3619c68379592ce1b423f813ad89e9a9842ed5df8620c77aa2ac8f757e398e29")),
    16: (("ldid/ldid_2.1.5-procursus7", "f0808557064279e2e4febe443ed1e4fed76de42abf3491a45caca14915fd0895"),
         ("libplist/libplist3_2.2.0+git20230130.4b50a5a", "87f3e16108cc943d1c22a77a7f6bbcdef1d2f48bab0a23f867833e09dbd7d3ea"),
         ("zip/zip_3.0-12", "c0d5973f96b118199055de777e1c4f73d2c9fea66688f3819e68fcd9c5479090"),
         ("unzip/unzip_6.0-28", "bb99bb63e5f3a9cac1da17816ed401f3c85c0ad16742943e6f95565a41395da9")),
}
# Translations and manuals take a lot of space, and nothing here needs the service for timed commands.
LEFT_OUT = "usr/share/locale/", "usr/share/man/", "usr/share/dict/", "Library/LaunchDaemons/com.apple.atrun.plist"
# iOS has its own.
OF_THE_SYSTEM = "private/etc/resolv.conf", "private/etc/localtime", "private/var/db/"
# Packages that work on the kernel, for which each jailbreak brings its own plug-in, and those that need them. As there is
# no plug-in here, APT would refuse to install anything.
WITHOUT = "libkrw0", "libdimentio0", "snaputil", "shshd"
# make-cydia.py has this script on iOS 11, too, whose tools are in the same places as those of iOS 12 to 14.
SCRIPT = """#!{jb}/usr/bin/sh
# Runs on each start of the device, as root.
export PATH={path}
if [ -e {jb}/prep_bootstrap.sh ]; then
    NO_PASSWORD_PROMPT=1 {jb}/usr/bin/sh {jb}/prep_bootstrap.sh
fi
for service in {jb}/Library/LaunchDaemons/*.plist; do
    [ -e "$service" ] && launchctl bootstrap system "$service"
done
# What the app wants to have installed: files with the identifier of the app as their name. iOS can install them only some time
# after the start. When it doesn't work, the file stays, next to the reason.
sign() {{ # <file>: signs the app the way that every jailbreak does, with its identifier. Apple's own signature can't be made here.
    work=/var/mobile/Install/.work
    rm -rf "$work"
    mkdir "$work"
    printf '<plist version="1.0"><dict><key>application-identifier</key><string>%s</string></dict></plist>' "$(basename "$1" .ipa)" > "$work/entitlements"
    (cd "$work" && unzip -q "$1" && ldid -Sentitlements Payload/*.app && zip -qry1 "$1.new" Payload) && mv "$1.new" "$1"
    rm -rf "$work"
}}
for file in /var/mobile/Install/*.ipa; do
    [ -e "$file" ] && [ -e {jb}/usr/bin/appinst ] || continue
    for try in 1 2 3 4 5 6; do
        sleep 10
        if appinst "$file" > "$file.txt" 2>&1; then
            rm -f "$file" "$file.txt"
            break
        fi
        grep -q "application-identifier entitlement" "$file.txt" && [ -z "$signed" ] && sign "$file" >> "$file.txt" 2>&1 && signed=1
    done
    signed=
    [ -e "$file" ] && mv "$file" "$file.failed"
done
exit 0
"""


# Like the packages of these projects
ELLEKIT = """Package: ellekit
Name: ElleKit
Version: 1.1.3+ios-qemu1
Architecture: {architecture}
Maintainer: Dhinak G <dhinak@dhinak.net>
Conflicts: com.ex.substitute, org.coolstar.libhooker, science.xnu.substitute, mobilesubstrate, com.saurik.substrate.safemode
Replaces: com.ex.libsubstitute, org.coolstar.libhooker, mobilesubstrate
Provides: mobilesubstrate (= 99), org.coolstar.libhooker (= 1.6.9)
Author: ElleKit Team
Section: Tweak Injection
Priority: optional
Description: ElleKit tweak injection libraries"""
PREFERENCELOADER = """Package: preferenceloader
Name: PreferenceLoader
Version: 2.2.6-1
Architecture: {architecture}
Maintainer: ProcursusTeam <support@procurs.us>
Depends: mobilesubstrate
Author: Dhinak G <dhinak@dhinak.net>
Section: System
Priority: optional
Description: load preferences in style"""
TWEAKS = "usr/lib/TweakInject/"  # /Library/MobileSubstrate/DynamicLibraries leads there


def fetch(directory, url, digest):
    path = os.path.join(directory, os.path.basename(url))
    if not os.path.exists(path):
        subprocess.run(["curl", "--fail", "--silent", "--show-error", "--location", "--retry", "3", "--output", path, url], check=True)
    with open(path, "rb") as file:
        data = file.read()
    if hashlib.sha256(data).hexdigest() != digest:
        raise SystemExit(f"{path} isn't the expected file")
    return data


def clean(name):
    """The place on the disk, where /etc and /var are links"""
    name = os.path.normpath(name)
    if name in (".", "etc", "var"):
        return ""
    return "private/" + name if name.startswith(("etc/", "var/")) else name


def members(data):
    """The files in an ar archive, which is what a package is."""
    offset = 8
    while offset < len(data):
        name, size = data[offset:offset + 16].decode().strip().rstrip("/"), int(data[offset + 48:offset + 58])
        yield name, data[offset + 60:offset + 60 + size]
        offset += 60 + size + size % 2


def appsync_packages(appsync, kind):
    """The control file and the contents, as for add_package, of AppSync Unified and appinst. kind: where the variant for a place is"""
    def control(name):
        with open(os.path.join(appsync, name)) as file:
            lines = [line for line in file.read().strip().splitlines() if not line.startswith("Architecture:")]
        lines.sort(key=lambda line: not line.startswith("Package:"))  # comes first here
        return "\n".join(lines[:1] + ["Architecture: {architecture}"] + lines[1:])

    def built(name):
        return os.path.abspath(os.path.join(appsync, name))

    return [(control("control.appsync"), {
        **{f"{TWEAKS}AppSyncUnified-{name}.dylib": built(f"{kind}AppSyncUnified-{name}.dylib") for name in ("installd", "FrontBoard")},
        **{f"{TWEAKS}AppSyncUnified-{name}.plist": built(f"AppSyncUnified-{name}.plist") for name in ("installd", "FrontBoard")},
        "usr/share/doc/ai.akemi.appsyncunified/LICENSE": built("LICENSE.AppSync")}),
            (control("control.appinst"), {
        "usr/bin/appinst": built(kind + "appinst"),
        "usr/share/doc/ai.akemi.appinst/LICENSE": built("LICENSE.AppSync"),
        "usr/share/doc/ai.akemi.appinst/LICENSE.libzip": built("LICENSE.libzip")})]


def start_script(jailbreak):
    folders = [f"{part}/{name}" for part in ("/usr/local", "/usr", "") for name in ("sbin", "bin")]
    path = ":".join([jailbreak + name for name in folders] + (folders[2:] if jailbreak else []))
    return SCRIPT.format(jb=jailbreak, path=path).encode()


def main(system, directory, tweaks, output_path, appsync):
    os.makedirs(directory, exist_ok=True)
    jailbreak = "/var/jb" if system >= 15 else ""
    root = "private/var/jb/" if jailbreak else ""
    database = root + "Library/dpkg/"
    left_out = tuple(root + name for name in LEFT_OUT) + OF_THE_SYSTEM
    files = {}  # name: (entry, contents), later ones replace earlier ones

    def add(name, contents=b"", mode=0o644, like=None, kind=tarfile.REGTYPE, target=""):
        info = tarfile.TarInfo(name)
        info.type, info.mode, info.linkname, info.size = kind, mode, target, len(contents)
        if like:
            info.uid, info.gid, info.mtime = like.uid, like.gid, like.mtime
        files[name] = info, contents

    def add_all(archive, move=lambda name: name):
        names = []
        for member in archive:
            name = clean(member.name)
            if not name or not name.startswith(root[:-1]):
                continue
            names.append("/" + name.removeprefix("private/"))
            if name.startswith(left_out):
                continue
            contents = archive.extractfile(member).read() if member.isreg() else b""
            target = clean(member.linkname) if member.islnk() else member.linkname
            add(move(name), contents, member.mode, member, member.type, target)
        return names

    base = subprocess.run(["zstd", "-dc"], input=fetch(directory, *BASE[system]), stdout=subprocess.PIPE, check=True).stdout
    with tarfile.open(fileobj=io.BytesIO(base)) as archive:
        add_all(archive)

    for package in WITHOUT:
        if f"{database}info/{package}.list" not in files:
            continue
        for name in files[f"{database}info/{package}.list"][1].decode().split():
            entry = files.get(clean(name.lstrip("/")))
            if entry and not entry[0].isdir():
                del files[entry[0].name]
        for name in [name for name in files if name.startswith(f"{database}info/{package}.")]:
            del files[name]
    add(database + "status", "\n\n".join(
        entry for entry in files[database + "status"][1].decode().strip().split("\n\n")
        if entry.split("\n", 1)[0].removeprefix("Package: ") not in WITHOUT).encode() + b"\n")

    def unpack(name, data):
        """The files of a part of a package, whichever way it is packed"""
        if name.endswith(".zst"):
            data = subprocess.run(["zstd", "-dc"], input=data, stdout=subprocess.PIPE, check=True).stdout
        return tarfile.open(fileobj=io.BytesIO(data))

    def add_deb(data, move=lambda name: name):
        """Adds a package as it is, and returns its triggers."""
        package = dict(members(data))
        with unpack(*next(part for part in package.items() if part[0].startswith("data.tar"))) as archive:
            names = add_all(archive, move)
        triggers, others = b"", {}
        with unpack(*next(part for part in package.items() if part[0].startswith("control.tar"))) as archive:
            for member in archive:
                if member.isreg():
                    others[os.path.basename(member.name)] = member, archive.extractfile(member).read()
        control = others.pop("control")[1].decode().strip()
        title, rest = control.split("\n", 1)
        package = title.split()[1]
        for name, (member, contents) in others.items():
            add(f"{database}info/{package}.{name}", contents, member.mode)
        if "triggers" in others:
            triggers = b"".join(line.split()[1] + f" {package}\n".encode() for line in others["triggers"][1].splitlines() if line)
        add(f"{database}info/{package}.list", "".join(name + "\n" for name in ["/.", *(["/var"] if root else []), *names]).encode())
        status = files[database + "status"][1].decode().strip()
        add(database + "status", f"{status}\n\n{title}\nStatus: install ok installed\n{rest}\n\n".encode())
        return triggers

    # The apps that show up at the first start are those in /Applications.
    triggers = add_deb(fetch(directory, *SILEO[system]),
                       lambda name: name.replace(root + "Applications/Sileo.app", "Applications/Sileo.app"))
    if root:
        add(root + "Applications/Sileo.app", kind=tarfile.SYMTYPE, mode=0o755, target="/Applications/Sileo.app")
    if database + "triggers/File" in files:
        triggers = files[database + "triggers/File"][1] + triggers
    add(database + "triggers", kind=tarfile.DIRTYPE, mode=0o755)
    add(database + "triggers/File", triggers)

    def add_package(control, contents):
        """contents: {place: a file's name in the directory with tweaks, the target of a link after "->", or None for a folder}"""
        names = {"/."}
        for place, source in contents.items():
            parts = (root.removeprefix("private/") + place).split("/")
            names |= {"/" + "/".join(parts[:count]) for count in range(1, len(parts) + 1)}
            for folder in ["/".join(place.split("/")[:count]) for count in range(1, place.count("/") + 1)]:
                if root + folder not in files:
                    add(root + folder, kind=tarfile.DIRTYPE, mode=0o755)
            if source is None:
                add(root + place, kind=tarfile.DIRTYPE, mode=0o755)
            elif source.startswith("->"):
                add(root + place, kind=tarfile.SYMTYPE, mode=0o755, target=source[2:])
            else:
                with open(os.path.join(tweaks, source), "rb") as file:
                    add(root + place, file.read())
        name, rest = control.format(architecture="iphoneos-arm64" if root else "iphoneos-arm").split("\n", 1)
        add(f"{database}info/{name.split()[1]}.list", "".join(name + "\n" for name in sorted(names)).encode())
        status = files[database + "status"][1].decode().strip()
        add(database + "status", f"{status}\n\n{name}\nStatus: install ok installed\n{rest}\n\n".encode())

    add_package(ELLEKIT, {
        "usr/lib/libellekit.dylib": "libellekit.dylib",
        "usr/lib/ellekit/libinjector.dylib": "libinjector.dylib",
        "usr/lib/ellekit/MobileSafety.dylib": "libsafemode-ui.dylib",
        "usr/lib/TweakInject.dylib": "->ellekit/libinjector.dylib",
        "usr/lib/TweakLoader.dylib": "->ellekit/libinjector.dylib",
        "usr/lib/libsubstrate.dylib": "->libellekit.dylib",
        "usr/lib/libhooker.dylib": "->libellekit.dylib",
        "usr/lib/libblackjack.dylib": "->libellekit.dylib",
        TWEAKS[:-1]: None,
        "Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate": "->../../../usr/lib/libellekit.dylib",
        "Library/MobileSubstrate/DynamicLibraries": "->../../" + TWEAKS[:-1],
        "usr/share/doc/ellekit/LICENSE": "LICENSE.ElleKit"})
    kind = "rootless/" if root else ""  # It has the places of the settings inside.
    add_package(PREFERENCELOADER, {
        "usr/lib/libprefs.dylib": kind + "libprefs.dylib",
        TWEAKS + "PreferenceLoader.dylib": kind + "PreferenceLoader.dylib",
        TWEAKS + "PreferenceLoader.plist": "PreferenceLoader.plist",
        "usr/include/libprefs/prefs.h": "prefs.h",
        "Library/PreferenceBundles": None,
        "Library/PreferenceLoader/Preferences": None,
        "usr/share/doc/preferenceloader/LICENSE": "LICENSE.PreferenceLoader"})

    for name, digest in SIGNING[system]:
        place, ending = ("-rootless", "iphoneos-arm64") if root else ("", "iphoneos-arm")
        add_deb(fetch(directory, f"{PROCURSUS}pool/main/iphoneos-arm64{place}/{system * 100 + 300}/{name}_{ending}.deb", digest))
    for control, contents in appsync_packages(appsync, kind):
        add_package(control, contents)
    files[root + "usr/bin/appinst"][0].mode = 0o755

    add(root + "usr/libexec/ios-qemu-start", start_script(jailbreak), 0o755)
    # From iOS 15 on, Sileo uses the tools of a bootstrap only when it finds the mark of a jailbreak that it knows. This mark stands for
    # one like here: Procursus in /var/jb, with nothing changed in the system.
    if root:
        add(root + ".installed_dopamine", mode=0o644)

    output = io.BytesIO()
    with tarfile.open(fileobj=output, mode="w", format=tarfile.USTAR_FORMAT) as archive:
        for info, contents in sorted(files.values(), key=lambda file: not file[0].isdir()):  # hard links stay behind
            archive.addfile(info, io.BytesIO(contents))
    with open(output_path, "wb") as file:
        file.write(gzip.compress(output.getvalue(), 9, mtime=0))
    print(f"{len(files)} files, {os.path.getsize(output_path) >> 20} MB")


if __name__ == "__main__":
    if len(sys.argv) != 6 or sys.argv[1] not in map(str, BASE):
        raise SystemExit(__doc__)
    main(int(sys.argv[1]), *sys.argv[2:])
