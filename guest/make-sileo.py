#!/usr/bin/env python3
"""Packs Sileo and the tools it needs, for iOS 16. The app puts them on the disk of a new device.

Usage: make-sileo.py <directory for downloads> <output.tar.gz>

Both come from their projects and stay as they are: the base system of Procursus for iOS 16, which has all its files
in /var/jb, and Sileo from its own repository. /etc/apt in there tells Sileo where to look for more packages.

What this adds is what an installer for a real device does: Sileo is in the package database, and a script runs on each
start. The first time, it lets Procursus set itself up. Then it starts the services of the packages.
"""
import gzip
import hashlib
import io
import os
import subprocess
import sys
import tarfile

BASE = ("https://apt.procurs.us/bootstraps/1900/bootstrap-iphoneos-arm64.tar.zst",
        "8354c3aa1ecdad8ebc47d9a76dfca6f830a2b757278068bd33b98bf1d638a9cb")
SILEO = ("https://repo.getsileo.app/pool/org.coolstar.sileo_2.5.1_iphoneos-arm64.deb",
         "8e3c90e5a7d32f4ca207a0ac30d3cfa8a13dca86a2b4e11cb3f9e5c68d7bc97a")
ROOT = "private/var/jb/"
DATABASE = ROOT + "Library/dpkg/"
APP = ROOT + "Applications/Sileo.app"
MARK = ROOT + ".installed_dopamine"
START = ROOT + "usr/libexec/ios-qemu-start"
# Translations and manuals take a lot of space, and nothing here needs the service for timed commands.
LEFT_OUT = tuple(ROOT + name for name in (
    "usr/share/locale/", "usr/share/man/", "usr/share/dict/",
    "Library/LaunchDaemons/com.apple.atrun.plist"))
# Packages that work on the kernel, for which each jailbreak brings its own plug-in, and those that need them. As there is
# no plug-in here, APT would refuse to install anything.
WITHOUT = "libkrw0", "libdimentio0", "snaputil", "shshd"
SCRIPT = b"""#!/var/jb/usr/bin/sh
# Runs on each start of the device, as root.
export PATH=/var/jb/usr/local/sbin:/var/jb/usr/local/bin:/var/jb/usr/sbin:/var/jb/usr/bin:/var/jb/sbin:/var/jb/bin:/usr/sbin:/usr/bin:/sbin:/bin
if [ -e /var/jb/prep_bootstrap.sh ]; then
    NO_PASSWORD_PROMPT=1 /var/jb/usr/bin/sh /var/jb/prep_bootstrap.sh
fi
for service in /var/jb/Library/LaunchDaemons/*.plist; do
    [ -e "$service" ] && launchctl bootstrap system "$service"
done
exit 0
"""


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
    """The place on the disk, where /var is a link"""
    name = os.path.normpath(name)
    return "" if name in (".", "var") else "private/" + name


def members(data):
    """The files in an ar archive, which is what a package is."""
    offset = 8
    while offset < len(data):
        name, size = data[offset:offset + 16].decode().strip().rstrip("/"), int(data[offset + 48:offset + 58])
        yield name, data[offset + 60:offset + 60 + size]
        offset += 60 + size + size % 2


def main(directory, output_path):
    os.makedirs(directory, exist_ok=True)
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
            if not name.startswith(ROOT[:-1]):
                continue
            names.append(name.removeprefix("private"))
            if name.startswith(LEFT_OUT):
                continue
            contents = archive.extractfile(member).read() if member.isreg() else b""
            target = clean(member.linkname) if member.islnk() else member.linkname
            add(move(name), contents, member.mode, member, member.type, target)
        return names

    base = subprocess.run(["zstd", "-dc"], input=fetch(directory, *BASE), stdout=subprocess.PIPE, check=True).stdout
    with tarfile.open(fileobj=io.BytesIO(base)) as archive:
        add_all(archive)

    for package in WITHOUT:
        for name in files[f"{DATABASE}info/{package}.list"][1].decode().split():
            entry = files.get(clean(name.lstrip("/")))
            if entry and not entry[0].isdir():
                del files[entry[0].name]
        for name in [name for name in files if name.startswith(f"{DATABASE}info/{package}.")]:
            del files[name]
    add(DATABASE + "status", "\n\n".join(
        entry for entry in files[DATABASE + "status"][1].decode().strip().split("\n\n")
        if entry.split("\n", 1)[0].removeprefix("Package: ") not in WITHOUT).encode() + b"\n")

    package = dict(members(fetch(directory, *SILEO)))
    # The apps that show up at the first start are those in /Applications.
    with tarfile.open(fileobj=io.BytesIO(package["data.tar.xz"])) as archive:
        names = add_all(archive, lambda name: name.replace(APP, "Applications/Sileo.app"))
    add(APP, kind=tarfile.SYMTYPE, mode=0o755, target="/Applications/Sileo.app")
    triggers = b""
    with tarfile.open(fileobj=io.BytesIO(package["control.tar.xz"])) as archive:
        for member in archive:
            name = os.path.basename(member.name)
            if not member.isreg():
                continue
            contents = archive.extractfile(member).read()
            if name == "control":
                control = contents.decode().strip()
            else:
                add(f"{DATABASE}info/org.coolstar.sileo.{name}", contents, member.mode)
            if name == "triggers":
                triggers = b"".join(line.split()[1] + b" org.coolstar.sileo\n" for line in contents.splitlines() if line)
    add(f"{DATABASE}info/org.coolstar.sileo.list", "".join(name + "\n" for name in ["/.", "/var", *names]).encode())
    if DATABASE + "triggers/File" in files:
        triggers = files[DATABASE + "triggers/File"][1] + triggers
    add(DATABASE + "triggers", kind=tarfile.DIRTYPE, mode=0o755)
    add(DATABASE + "triggers/File", triggers)
    status = files[DATABASE + "status"][1].decode().strip()
    name, rest = control.split("\n", 1)
    add(DATABASE + "status", f"{status}\n\n{name}\nStatus: install ok installed\n{rest}\n\n".encode())
    add(START, SCRIPT, 0o755)
    # Sileo uses the tools of a bootstrap only when it finds the mark of a jailbreak that it knows. This mark stands for
    # one like here: Procursus in /var/jb, with nothing changed in the system.
    add(MARK, mode=0o644)

    output = io.BytesIO()
    with tarfile.open(fileobj=output, mode="w", format=tarfile.USTAR_FORMAT) as archive:
        for info, contents in sorted(files.values(), key=lambda file: not file[0].isdir()):  # hard links stay behind
            archive.addfile(info, io.BytesIO(contents))
    with open(output_path, "wb") as file:
        file.write(gzip.compress(output.getvalue(), 9, mtime=0))
    print(f"{len(files)} files, {os.path.getsize(output_path) >> 20} MB")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    main(*sys.argv[1:])
