/* The dyld of iOS 8.4 ignores DYLD_INSERT_LIBRARIES for the installer, and lets no library that is only linked
 * interpose. There, this does it: what the installer itself calls goes to the replacements. appsync.c includes this at
 * its end. It changes nothing where dyld has done the same already. */
extern const unsigned char *_dyld_get_image_header(unsigned);
extern long _dyld_get_image_vmaddr_slide(unsigned);

static const struct { const char *name; const void *replacement; } as_names[] = {
    {"_MISValidateSignature", (const void *)as_MISValidateSignature},
    {"_MISValidateSignatureAndCopyInfo", (const void *)as_MISValidateSignatureAndCopyInfo},
    {"_SecCertificateCreateWithData", (const void *)as_SecCertificateCreateWithData},
    {"_SecCertificateCopySubjectSummary", (const void *)as_SecCertificateCopySubjectSummary},
    {"_SecCertificateCopyOrganization", (const void *)as_SecCertificateCopyOrganization},
    {"_csops", (const void *)as_csops},
};

__attribute__((constructor)) static void as_rebind(void)
{
    if (!in_installd()) return;
    /* The first image is the program: struct mach_header, and then the load commands. */
    const unsigned char *header = _dyld_get_image_header(0), *command = header + 28;
    const long slide = _dyld_get_image_vmaddr_slide(0);
    const unsigned count = le32(header + 16);
    const unsigned char *symbols = 0, *strings = 0, *indirect = 0;
    unsigned long linkedit = 0;
    for (unsigned i = 0; i < count; i++, command += le32(command + 4)) {
        if (le32(command) == 1 && !strcmp((const char *)command + 8, "__LINKEDIT")) {
            linkedit = slide + le32(command + 24) - le32(command + 32);
        }
    }
    if (!linkedit) return;
    command = header + 28;
    for (unsigned i = 0; i < count; i++, command += le32(command + 4)) {
        if (le32(command) == 2) {           /* LC_SYMTAB */
            symbols = (const unsigned char *)linkedit + le32(command + 8);
            strings = (const unsigned char *)linkedit + le32(command + 16);
        } else if (le32(command) == 11) {   /* LC_DYSYMTAB */
            indirect = (const unsigned char *)linkedit + le32(command + 56);
        }
    }
    if (!symbols || !indirect) return;
    command = header + 28;
    for (unsigned i = 0; i < count; i++, command += le32(command + 4)) {
        if (le32(command) != 1) continue;
        for (unsigned s = 0; s < le32(command + 48); s++) {
            const unsigned char *section = command + 56 + 68 * s;
            const unsigned type = le32(section + 56) & 0xff;
            if (type != 6 && type != 7) continue;   /* pointers to the symbols of other images, lazy or not */
            const void **pointers = (const void **)(slide + le32(section + 32));
            for (unsigned p = 0; p < le32(section + 36) / 4; p++) {
                const unsigned symbol = le32(indirect + 4 * (le32(section + 60) + p));
                if (symbol & 0xc0000000) continue;  /* a local one */
                const char *name = (const char *)strings + le32(symbols + 12 * symbol);
                for (unsigned n = 0; n < sizeof(as_names) / sizeof(*as_names); n++) {
                    if (!strcmp(name, as_names[n].name) && pointers[p] != as_names[n].replacement) {
                        pointers[p] = as_names[n].replacement;
                    }
                }
            }
        }
    }
}
