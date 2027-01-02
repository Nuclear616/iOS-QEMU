#!/usr/bin/env python3
"""Packs Cydia and what it needs for the nand-install option of the emulator.

Usage: make-cydia.py <directory> <output.tar> <repair.tar>
       make-cydia.py --version-1 <directory> <output.tar.gz>
       make-cydia.py --64-bit <directory> <tools directory> <tweaks directory> <AppSync directory> <output.tar.gz>
       make-cydia.py --pin <directory> <package>...   (print a list of packages)

Downloads the packages in cydia-packages.txt to the directory, unless they already are
there, and checks them against that list. Unpacks them like dpkg would, and describes
them to dpkg as installed, so that Cydia can update them.

None of their scripts can run here. The two that matter do when the iPod starts, as
Cydia then installs what is in its AutoInstall folder.

Cydia is changed in two places, without which it does not start on iPhone OS 2, and not
after the emulator was closed at a bad time. It also gets a version above all others, as
it would replace itself with a version without these changes in a complete upgrade.

The second archive only has Cydia itself, to repair it where that already happened. It
leaves the list of installed packages alone.

With --version-1, it packs the last Cydia for iPhone OS 1, from cydia-1-packages.txt. The
emulator of Light Touch gets that one while a device is set up. It is not changed.

With --64-bit, it packs the last Cydia for 64-bit iOS, from cydia-64-packages.txt, with the packages of base tools
in the tools directory, which have 64-bit code. Neither is changed. What loads tweaks is from the next directory, see
.github/workflows/build-tweaks.yml, and AppSync Unified from the last one, see .github/workflows/build-appsync.yml.
"""
import gzip
import hashlib
import importlib.util
import io
import lzma
import os
import re
import struct
import sys
import tarfile
import urllib.request

SERVER = "https://cache.saurik.com/"
FOLDER = os.path.dirname(os.path.abspath(__file__))
LIST = os.path.join(FOLDER, "cydia-packages.txt")
LIST_1 = os.path.join(FOLDER, "cydia-1-packages.txt")
LIST_64 = os.path.join(FOLDER, "cydia-64-packages.txt")
FEATURES_64 = os.path.join(FOLDER, "cydia-64-features.txt")
# Its packages came without the address of their server.
SOURCES_1 = b"deb http://apt.saurik.com/ tangelo main\n"
# The base tools for 64-bit iOS that Cydia, its scripts and those of packages use, and what these need
TOOLS_64 = """bash bzip2 coreutils darwintools debianutils diffutils dpkg file-cmds findutils firmware-sbin gpgv grep gzip
    ldid libassuan0 libcrypt2 libgcrypt20 libgmp10 libgpg-error0 libintl8 libiosexec1 liblz4-1 liblzma5 libmd0
    libncursesw6 libnpth0 libpam-modules libpam2 libpcre2-8-0 libplist3 libreadline8 libssl3 libz-ng2 libzstd1
    ncurses-bin ncurses-term profile.d sed shell-cmds system-cmds tar uikittools xz-utils zstd""".split()
# Packages which others on Cydia's servers ask for, and whose newest versions there only have 32-bit code. These empty
# ones take their places, so that Cydia doesn't install those.
STAND_INS = {
    "apt7-lib": "Cydia has it built in, but for its helpers", "apt7": "Cydia has it built in", "base": "part of the set-up",
    "coreutils-bin": "part of coreutils", "gnupg": "gpgv is there instead", "lzma": "part of xz-utils",
    "ncurses": "part of libncursesw6", "pam": "part of libpam2", "pam-modules": "part of libpam-modules",
    "readline": "part of libreadline8", "gettext": "part of libintl8", "libutil": "part of iOS",
    "network-cmds": "not there", "diskdev-cmds": "part of iOS", "adv-cmds": "not there", "text-cmds": "part of coreutils",
    "ca-certificates": "iOS has its own", "zsh": "bash is there instead", "sh": "bash is there instead",
    "dash": "bash is there instead",
}
# Tools of which the server has a higher version, but only with 32-bit code
KEPT_64 = ("ldid",)
# Tools that need something of newer versions of iOS, and don't start on iOS 11
TOO_NEW_64 = ("usr/bin/w", "usr/bin/fs_usage")
DATABASE = "var/lib/dpkg/"
DATABASE_64 = "Library/dpkg/"  # var/lib/dpkg is a link to it
AUTO_INSTALL = "var/root/Media/Cydia/AutoInstall/"
INSTALL_AGAIN = ("cydia", "uikittools")
# Contains empty files in the places of the programs which mount the file system, for
# its script to replace with the actual ones
WITHOUT_FILES = ("firmware-sbin",)

CYDIA_BINARY = "Applications/Cydia.app/Cydia"
CYDIA_START = 0x4000   # address of the first byte in the file
CYDIA_CHANGES = [
    # It passes -1 to uregex_matches() for the start of the text. The ICU library of
    # iPhone OS 2 does not know that yet, and Cydia then quits. 0 has the same meaning.
    (0x17258,
     "0010e0e3",             # mvn r1, #0
     "0010a0e3"),            # mov r1, #0
    # It quits if its metadata.cb0 is too short. The file starts as a hole, for which the
    # iPod keeps the actual size to itself for minutes, and the emulator can be gone by
    # then. So instead, do the same as for an empty file.
    (0x5b7f8,
     "44019fe500009fe7004090e57c2300eb44619fe5",
     "000094e5"              # ldr r0, [r4]
     "0010a0e3" "0020a0e3"   # mov r1, #0; mov r2, #0
     "b82300eb"              # bl _ftruncate
     "b5ffffea"),            # b 0x5b6e4
]
# Put before the version, this makes it newer than all without one
CYDIA_EPOCH = b"1:"
# Also keeps the installed version. This replaces a file that asked for 1.1.27, which
# would now be the one without the changes.
PREFERENCES = b"Package: cydia\nPin: release a=now\nPin-Priority: 1001\n"
# APT keeps what it read in these files, and Cydia hangs with files that were only written
# in part when the emulator closed. The iPod empties this folder when it starts.
APT_CACHE = (b'Dir::Cache::pkgcache "/tmp/cydia-pkgcache.bin";\n'
             b'Dir::Cache::srcpkgcache "/tmp/cydia-srcpkgcache.bin";\n')


def archive_members(data):
    """The files in an ar archive, which is what a package is."""
    if data[:8] != b"!<arch>\n":
        raise ValueError("not a package")
    offset = 8
    while offset < len(data):
        name = data[offset:offset + 16].decode().strip().rstrip("/")
        size = int(data[offset + 48:offset + 58])
        yield name, data[offset + 60:offset + 60 + size]
        offset += 60 + size + size % 2


def patch_cydia(program):
    """Makes the changes, and corrects the hashes of these pages in the signature."""
    program = bytearray(program)
    command = 28
    for _ in range(struct.unpack_from("<I", program, 16)[0]):
        kind, size, signature = struct.unpack_from("<III", program, command)
        if kind == 0x1d:   # LC_CODE_SIGNATURE
            break
        command += size
    else:
        raise ValueError("Cydia is not signed")
    for i in range(struct.unpack_from(">I", program, signature + 8)[0]):
        directory = signature + struct.unpack_from(">I", program, signature + 16 + i * 8)[0]
        if struct.unpack_from(">I", program, directory)[0] == 0xfade0c02:
            break
    else:
        raise ValueError("Cydia has an unknown signature")
    hashes, = struct.unpack_from(">I", program, directory + 16)
    limit, hash_size, hash_type, _, page_shift = struct.unpack_from(">IBBBB", program, directory + 32)
    if (hash_size, hash_type) != (20, 1):
        raise ValueError("Cydia has an unknown signature")
    for address, old, new in CYDIA_CHANGES:
        offset, old, new = address - CYDIA_START, bytes.fromhex(old), bytes.fromhex(new)
        if program[offset:offset + len(old)] != old:
            raise ValueError("this is a different Cydia")
        program[offset:offset + len(new)] = new
        for page in range(offset >> page_shift, (offset + len(new) - 1 >> page_shift) + 1):
            contents = program[page << page_shift:min((page + 1) << page_shift, limit)]
            slot = directory + hashes + page * hash_size
            program[slot:slot + hash_size] = hashlib.sha1(contents).digest()
    return bytes(program)


def patch_control(data):
    """The control archive of Cydia with the changed version."""
    result = io.BytesIO()
    with tarfile.open(fileobj=io.BytesIO(data)) as source, \
         gzip.GzipFile(fileobj=result, mode="wb", mtime=0) as packed, \
         tarfile.open(fileobj=packed, mode="w", format=tarfile.USTAR_FORMAT) as output:
        for member in source:
            contents = source.extractfile(member).read() if member.isfile() else b""
            if clean(member.name) == "control":
                before, version, after = contents.partition(b"\nVersion: ")
                if not version or after.split(b"\n")[0] != b"1.1.27":
                    raise ValueError("this is a different Cydia")
                contents = before + version + CYDIA_EPOCH + after
                member.size = len(contents)
            output.addfile(member, io.BytesIO(contents))
    return result.getvalue()


def patch_package(data):
    """The package of Cydia with the changed program and version."""
    result = [data[:8]]
    for name, contents in archive_members(data):
        if name == "control.tar.gz":
            contents = patch_control(contents)
        elif name.startswith("data."):
            if not name.endswith(".lzma"):
                raise ValueError("this is a different Cydia")
            tar = lzma.decompress(contents)
            with tarfile.open(fileobj=io.BytesIO(tar)) as files:
                member = next(m for m in files if clean(m.name) == CYDIA_BINARY)
            start, end = member.offset_data, member.offset_data + member.size
            contents = lzma.compress(tar[:start] + patch_cydia(tar[start:end]) + tar[end:],
                                     format=lzma.FORMAT_ALONE)
        result.append(f"{name:<16}{0:<12}{0:<6}{0:<6}{'100644':<8}{len(contents):<10}`\n".encode())
        result.append(contents + b"\n" * (len(contents) % 2))
    return b"".join(result)


def open_package(data):
    """The two tar archives in a package: about it, and its files."""
    found = {}
    for name, contents in archive_members(data):
        if name.endswith((".lzma", ".xz")):
            contents = lzma.decompress(contents)
        elif name.endswith(".zst"):
            import zstandard
            contents = zstandard.ZstdDecompressor().stream_reader(io.BytesIO(contents)).read()
        kind = name.split(".")[0]
        if kind in ("control", "data"):
            found[kind] = tarfile.open(fileobj=io.BytesIO(contents), mode="r:*")
    return found["control"], found["data"]


def clean(name):
    parts = [part for part in name.split("/") if part not in ("", ".")]
    if ".." in parts:
        raise ValueError(f"unexpected path {name}")
    return "/".join(parts)


def fetch(directory, name, digest):
    path = os.path.join(directory, os.path.basename(name))
    if not os.path.exists(path):
        # A plain User-Agent: apt.procurs.us answers the default one of urllib with 403.
        request = urllib.request.Request(name if "://" in name else SERVER + name, headers={"User-Agent": "curl/8"})
        with urllib.request.urlopen(request, timeout=60) as response:
            data = response.read()
        with open(path, "wb") as file:
            file.write(data)
    with open(path, "rb") as file:
        data = file.read()
    if hashlib.sha256(data).hexdigest() != digest:
        sys.exit(f"{path} is not the expected package")
    return data


class Output:
    def __init__(self, file, folder=""):
        """The folder is the one that has /etc, /tmp and /var, for an output that spells it out."""
        name, file = (None, file) if isinstance(file, io.BytesIO) else (file, None)
        self.contents = file
        self.tar = tarfile.open(name, "w", file, format=tarfile.USTAR_FORMAT)
        self.folders = set()
        self.folder = folder
        self.database = DATABASE

    def place(self, name):
        return self.folder + name if name.split("/")[0] in ("etc", "tmp", "var") else name

    def add(self, member, name, data=b""):
        name = self.place(name)
        if member.isdir():
            if name in self.folders:
                return
            self.folders.add(name)
        info = tarfile.TarInfo(name)
        info.type, info.mode = member.type, member.mode
        info.uid, info.gid, info.mtime = member.uid, member.gid, member.mtime
        info.linkname = self.place(clean(member.linkname)) if member.islnk() else member.linkname
        info.size = len(data)
        self.tar.addfile(info, io.BytesIO(data))

    def add_folder(self, name):
        name = self.place(name)
        if name not in self.folders:
            self.folders.add(name)
            info = tarfile.TarInfo(name)
            info.type, info.mode = tarfile.DIRTYPE, 0o755
            self.tar.addfile(info)

    def add_link(self, name, target):
        info = tarfile.TarInfo(self.place(name))
        info.type, info.linkname, info.mode = tarfile.SYMTYPE, target, 0o755
        self.tar.addfile(info)

    def add_file(self, name, data, mode=0o644):
        name = self.place(name)
        info = tarfile.TarInfo(name)
        info.mode, info.size = mode, len(data)
        self.tar.addfile(info, io.BytesIO(data))


def add_settings(output):
    output.add_file("etc/apt/preferences", PREFERENCES)
    output.add_file("etc/apt/apt.conf.d/cache", APT_CACHE)
    # Keeps Cydia from moving folders to another partition, as the iPod only has one
    output.add_file(".cydia_no_stash", b"")


def make_repair(contents, output_path):
    """Puts back the files, and leaves it to the package to correct the database."""
    output = Output(output_path)
    data = open_package(contents)[1]
    for member in data:
        path = clean(member.name)
        if path:
            output.add(member, path, data.extractfile(member).read() if member.isfile() else b"")
    output.add_file(AUTO_INSTALL + "cydia.deb", contents)
    add_settings(output)
    output.tar.close()


def listed(directory, list_path):
    """The names and contents of the packages in the list."""
    os.makedirs(directory, exist_ok=True)
    with open(list_path) as file:
        packages = [line.split() for line in file if line.strip() and line[0] != "#"]
    for name, digest in packages:
        yield name, fetch(directory, name, digest)


def check(status):
    """Cydia removes or replaces packages if one of them needs something that isn't there."""
    def names(entry, *fields):
        lists = re.findall(r"(?m)^(?:%s): (.*)$" % "|".join(fields), entry)
        return [[re.sub(r"[\s(:].*", "", one.strip()) for one in part.split("|")] for text in lists for part in text.split(",")]
    there = {name for entry in status for group in names(entry, "Package", "Provides") for name in group}
    for entry in status:
        for group in names(entry, "Depends", "Pre-Depends"):
            assert there.intersection(group), f"{names(entry, 'Package')[0][0]} needs {' or '.join(group)}"


def pack(packages, output, repair_path=None, more_status=(), without=(), kept=()):
    """Adds the packages but for some of their files, and what dpkg knows about them. The kept ones never get replaced."""
    status = list(more_status)
    for name, contents in packages:
        if repair_path and os.path.basename(name).startswith("cydia_"):
            contents = patch_package(contents)
            make_repair(contents, repair_path)
        control, data = open_package(contents)
        about = {clean(m.name): (m, control.extractfile(m).read()) for m in control if m.isfile()}
        text = about["control"][1].decode().strip("\n")
        package = text.split("Package:", 1)[1].split("\n", 1)[0].strip()

        if repair_path and package in INSTALL_AGAIN:
            output.add_file(AUTO_INSTALL + package + ".deb", contents)

        paths = ["/."]
        for member in data:
            path = clean(member.name)
            if path:
                paths.append("/" + path)
                if package in WITHOUT_FILES or path in without:
                    continue
                output.add(member, path, data.extractfile(member).read() if member.isfile() else b"")
        info = output.database + "info/" + package + "."
        output.add_file(info + "list", "".join(path + "\n" for path in paths).encode())
        for kind, (member, script) in about.items():
            if kind != "control":
                output.add_file(info + kind, script, member.mode & 0o777)

        if package in kept:
            text = re.sub(r"(?m)^Version: ", "Version: 99:", text)
        first, rest = text.split("\n", 1)
        entry = f"{first}\nStatus: install ok installed\n{rest}"
        if "conffiles" in about:
            entry += "\nConffiles:"
            for path in about["conffiles"][1].decode().split():
                original = data.extractfile(next(m for m in data if clean(m.name) == clean(path)))
                entry += f"\n {path} {hashlib.md5(original.read()).hexdigest()}"
        status.append(entry)
    if more_status: # The scripts of the older ones add some of what they need on the device.
        check(status)
    output.add_file(output.database + "status", ("\n\n".join(status) + "\n\n").encode())
    output.add_file(output.database + "available", b"")


def main(directory, output_path, repair_path):
    output = Output(output_path)
    pack(listed(directory, LIST), output, repair_path)
    add_settings(output)
    output.tar.close()


def version_1(directory, output_path):
    output = Output(io.BytesIO(), folder="private/")
    pack(listed(directory, LIST_1), output)
    output.add_file("etc/apt/sources.list.d/saurik.list", SOURCES_1)
    finish(output, output_path)


def imports(program):
    """What a 64-bit program wants from the system's libraries."""
    names = set()
    if program[:4] != b"\xcf\xfa\xed\xfe":
        return names
    position = 32
    for _ in range(struct.unpack_from("<I", program, 16)[0]):
        command, size = struct.unpack_from("<II", program, position)
        if command == 2: # LC_SYMTAB
            symbols, count, strings = struct.unpack_from("<III", program, position + 8)
            for i in range(count):
                name, kind = struct.unpack_from("<IB", program, symbols + 16 * i)
                if kind & 0xef == 1: # external and undefined
                    names.add(program[strings + name:program.index(b"\0", strings + name)])
        position += size
    return names


def tools_64(directory):
    """The packages of base tools, in the names that the workflow which builds them gave them."""
    files = sorted(name for name in os.listdir(directory) if name.endswith(".deb"))
    for package in TOOLS_64:
        name, = [name for name in files if name.split("_")[0] == package]
        with open(os.path.join(directory, name), "rb") as file:
            contents = file.read()
        for member in (data := open_package(contents)[1]):
            # iOS 11 doesn't have this function: such a program crashes, at the latest when it wants to use it.
            assert not member.isfile() or b"_strchrnul" not in imports(data.extractfile(member).read()), member.name
        yield name, contents


# Cydia's packages for what loads tweaks, and the files. Others need the first one by its name, so ElleKit's loader has it here.
# The version keeps Cydia from putting the ones from its repositories in their places: those need a jailbreak of the kernel.
TWEAKS = "usr/lib/TweakInject"  # The loader looks there.
TWEAKS_64 = (("""Package: mobilesubstrate
Status: install ok installed
Priority: optional
Section: System
Maintainer: iOS QEMU
Architecture: iphoneos-arm
Version: 1:0.9.9000+ios-qemu1
Replaces: com.saurik.substrate.safemode
Provides: com.saurik.substrate.safemode, org.coolstar.libhooker
Conflicts: com.ex.substitute, science.xnu.substitute
Description: loads tweaks, with the loader of ElleKit
Name: Substrate for iOS QEMU
Author: ElleKit Team""", {
    "usr/lib/ellekit/libinjector.dylib": "ios11/libinjector.dylib",
    "usr/lib/ellekit/MobileSafety.dylib": "ios11/MobileSafety.dylib",
    "usr/lib/libsubstrate.dylib": "ios11/libsubstrate.dylib",
    "usr/lib/TweakInject.dylib": "->ellekit/libinjector.dylib",
    "Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate": "->../../../usr/lib/libsubstrate.dylib",
    "Library/MobileSubstrate/DynamicLibraries": "->../../" + TWEAKS,
    "usr/share/doc/mobilesubstrate/LICENSE": "LICENSE.ElleKit",
}), ("""Package: preferenceloader
Status: install ok installed
Priority: optional
Section: System
Maintainer: iOS QEMU
Architecture: iphoneos-arm
Version: 1:2.2.6
Depends: mobilesubstrate
Description: load preferences in style
Name: PreferenceLoader
Author: Dhinak G <dhinak@dhinak.net>""", {
    "usr/lib/libprefs.dylib": "ios11/libprefs.dylib",
    TWEAKS + "/PreferenceLoader.dylib": "ios11/PreferenceLoader.dylib",
    TWEAKS + "/PreferenceLoader.plist": "PreferenceLoader.plist",
    "usr/include/libprefs/prefs.h": "prefs.h",
    "Library/PreferenceBundles": None,
    "Library/PreferenceLoader/Preferences": None,
    "usr/share/doc/preferenceloader/LICENSE": "LICENSE.PreferenceLoader",
}))


def add_tweaks(output, tweaks, appsync):
    """Adds these packages and AppSync Unified, and returns what dpkg knows about them."""
    spec = importlib.util.spec_from_file_location("make_sileo", os.path.join(FOLDER, "make-sileo.py"))
    sileo = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(sileo)
    packages = [*TWEAKS_64]
    for control, contents in sileo.appsync_packages(appsync, ""):
        packages.append((control.format(architecture="iphoneos-arm").replace("\n", "\nStatus: install ok installed\n", 1), contents))
    # A service that VirtualPhone.swift adds runs it on each start. It installs the IPA files that the app has put on the device.
    output.add_file("usr/libexec/ios-qemu-start", sileo.start_script(""), 0o755)
    for control, contents in packages:
        names = {"/."}
        for place, source in contents.items():
            parts = place.split("/")
            folders = ["/".join(parts[:count]) for count in range(1, len(parts))]
            names |= {"/" + name for name in [*folders, place]}
            for folder in folders:
                output.add_folder(folder)
            if source is None:
                output.add_folder(place)
            elif source.startswith("->"):
                output.add_link(place, source[2:])
            else:
                with open(os.path.join(tweaks, source), "rb") as file:
                    output.add_file(place, file.read(), 0o755 if place.startswith("usr/bin/") else 0o644)
        package = control.split("\n", 1)[0].split()[1]
        output.add_file(f"{output.database}info/{package}.list", "".join(name + "\n" for name in sorted(names)).encode())
    return [control for control, _ in packages]


def version_64(directory, tools, tweaks, appsync, output_path):
    output = Output(io.BytesIO(), folder="private/")
    output.database = DATABASE_64
    stand_ins = []
    for package, reason in STAND_INS.items():
        output.add_file(output.database + "info/" + package + ".list", b"/.\n")
        stand_ins.append(f"Package: {package}\nStatus: install ok installed\nPriority: required\nSection: System\n"
                         "Installed-Size: 0\nMaintainer: iOS QEMU\nArchitecture: iphoneos-arm\nVersion: 99:1\n"
                         f"Description: stand-in ({reason})\nTag: role::cydia")
    with open(FEATURES_64) as file:
        features = [line.split() for line in file if line[0] != "#"]
    for feature, number in features:
        name, about = "", "virtual dependency"
        if feature == "firmware":
            name, about = "\nName: iOS Firmware", "almost impressive Apple frameworks"
        output.add_file(output.database + "info/" + feature + ".list", b"/.\n")
        stand_ins.append(f"Package: {feature}\nEssential: yes\nStatus: install ok installed\nPriority: required\nSection: System\n"
                         f"Installed-Size: 0\nMaintainer: Jay Freeman (saurik) <saurik@saurik.com>\nArchitecture: iphoneos-arm\n"
                         f"Version: {number}\nDescription: {about}\nTag: role::cydia{name}")
    # Cydia adds those itself if this is not there.
    output.add_file("var/lib/cydia/firmware.ver", b"6\n")
    # These programs of Cydia only have 32-bit code. The last one is for encrypted disks, which this one isn't.
    replaced = {"du": b'exec /usr/bin/du "$@"', "cfversion": b"echo " + dict(features)["cy+lib.corefoundation"].encode(),
                "setnsfpn": b"exit 0"}
    folder = "usr/libexec/cydia/"
    pack([*listed(directory, LIST_64), *tools_64(tools)], output, more_status=stand_ins + add_tweaks(output, tweaks, appsync),
         without={folder + name for name in replaced}.union(TOO_NEW_64), kept=KEPT_64)
    for name, command in replaced.items():
        output.add_file(folder + name, b"#!/bin/bash\n" + command + b"\n", 0o755)
    output.add_link("bin/sh", "bash")
    output.add_link("usr/bin/sh", "bash")
    output.add_link("User", "/var/mobile")
    # APT's helpers, see apt-methods.m. They are one program, which does what its name says.
    with open(os.path.join(tools, "apt-methods"), "rb") as file:
        output.add_file("usr/lib/apt/methods/http", file.read(), 0o755)
    for name in ("https", "gpgv"):
        output.add_link("usr/lib/apt/methods/" + name, "http")
    # Keeps Cydia from moving folders to the other partition, where the system doesn't look for some of them
    output.add_file(".cydia_no_stash", b"")
    finish(output, output_path)


def finish(output, output_path):
    """Adds the folders which these packages leave to the script that put them on a device, and writes the archive."""
    for path in ("etc/apt", "etc/apt/apt.conf.d", "etc/apt/preferences.d", "var/cache/apt/archives/partial",
                 "var/lib/apt/lists/partial", "var/lib/apt/periodic", output.database + "updates",
                 output.database + "parts", output.database + "triggers", "var/log/apt"):
        output.add_folder(path)
    links = {member.name for member in output.tar.getmembers() if member.issym()}
    for name in output.tar.getnames():
        parts = name.split("/")
        for i in range(1, len(parts)):
            assert "/".join(parts[:i]) not in links, name + " is below a link"
    output.tar.close()
    with open(output_path, "wb") as file:
        file.write(gzip.compress(output.contents.getvalue(), mtime=0))


if __name__ == "__main__":
    if len(sys.argv) > 3 and sys.argv[1] == "--pin":
        for name in sys.argv[3:]:
            with open(os.path.join(sys.argv[2], name), "rb") as file:
                print("debs/" + name, hashlib.sha256(file.read()).hexdigest())
    elif len(sys.argv) == 4 and sys.argv[1] == "--version-1":
        version_1(*sys.argv[2:])
    elif len(sys.argv) == 7 and sys.argv[1] == "--64-bit":
        version_64(*sys.argv[2:])
    elif len(sys.argv) == 4:
        main(*sys.argv[1:])
    else:
        sys.exit(__doc__)
