# The GL plug-in of 64-bit iOS

iOS 11 draws its screen with OpenGL ES when there is no Metal device. `glengine64.c` is the plug-in that iOS's OpenGLES
framework loads for that (GLEngine): it hands every call to the GL host in the engine (`engine-patches/0002`, `-device
virt-gles`) through a system register.

iOS 11's loader takes the frameworks of system programs from the shared cache only, so the plug-in's code goes into the
place of Apple's GLEngine there. Nothing of Apple's is in this folder: the tools read your own copy of iOS 11.4.1 for the
iPhone 5s (iPhone6,1).

    export IOS11_CACHE=…/dyld_shared_cache_arm64 IOS11_DEVICETREE=… IOS11_WORK=/some/folder PYTHONDONTWRITEBYTECODE=1
    ANGLE_INCLUDE=… QEMU_SOURCE=… python3 gen64.py $IOS11_WORK/glengine64-table.h
    python3 glblob.py                             # -> $IOS11_WORK/patch.json
    python3 cachepatch.py disk.img gl apply       # the changes, and the hashes of the changed pages

For iOS 12.5.8 the same tools make their changes with `IOS=12` and `IOS12_CACHE`, `IOS12_WORK`; what differs is in `glblob.py` and
`../ios11/make-changes.py`. iOS 13 and 14 draw with an ES 3 context, which only backboardd gets there. iOS 12's GLEngine has the same tables, so `gl-offsets.json` is for both.

`cachepatch.py` also sets the flag of a development device (no activation server exists for this device), has CoreAnimation
draw the layers that only Metal can draw on the side with the rest, and gives it the row lengths of images with ES 2.
