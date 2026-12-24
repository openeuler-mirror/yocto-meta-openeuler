REALPV = "2.12"
PV = "2.12"

# Apply the patch set maintained in src-openeuler/grub2 (grub.patches).
# The source repository is checked out by do_fetch, so read grub.patches
# at do_patch time rather than at recipe-parse time.
GRUB_APPLY_OPENEULER_PATCHES ?= "1"
# Release 2.12-60 (manifest grub2 pin) carries 410 patches. Update this
# count together with the manifest pin so a stale or truncated grub.patches
# fails loudly instead of silently applying an older series.
GRUB_OPENEULER_EXPECTED_PATCH_COUNT ?= "410"
OPENEULER_LOCAL_NAME = "grub2"

# openEuler's grub-protect/secure-boot patches make the EFI build require
# libtasn1 (the RPM spec has BuildRequires: libtasn1-devel).
DEPENDS:append:class-target = "${@' libtasn1' if d.getVar('GRUB_APPLY_OPENEULER_PATCHES') == '1' else ''}"

SRC_URI:prepend = "file://grub-${PV}.tar.xz \
"

SRC_URI[sha256sum] = "b79ea44af91b93d17cd3fe80bdae6ed43770678a9a5ae192ccea803ebb657ee1"

CVE_CHECK_IGNORE = ""

# The following difference are for building version 2.12
# ===============================================================

# for version 2.12, the following patches for version 2.06 are not needed
SRC_URI:remove = " \
    file://determinism.patch \
    file://CVE-2021-3981-grub-mkconfig-Restore-umask-for-the-grub.cfg.patch \
    file://0001-configure.ac-Use-_zicsr_zifencei-extentions-on-riscv.patch \
    file://video-Remove-trailing-whitespaces.patch \
    file://CVE-2021-3695-video-readers-png-Drop-greyscale-support-to-fix-heap.patch \
    file://CVE-2021-3696-video-readers-png-Avoid-heap-OOB-R-W-inserting-huff.patch \
    file://video-readers-jpeg-Abort-sooner-if-a-read-operation-.patch \
    file://video-readers-jpeg-Refuse-to-handle-multiple-start-o.patch \
    file://CVE-2021-3697-video-readers-jpeg-Block-int-underflow-wild-pointer.patch \
    file://CVE-2022-28733-net-ip-Do-IP-fragment-maths-safely.patch \
    file://CVE-2022-28734-net-http-Fix-OOB-write-for-split-http-headers.patch \
    file://CVE-2022-28734-net-http-Error-out-on-headers-with-LF-without-CR.patch \
    file://CVE-2022-28735-kern-efi-sb-Reject-non-kernel-files-in-the-shim_lock.patch \
    file://0001-font-Fix-size-overflow-in-grub_font_get_glyph_intern.patch \
    file://CVE-2022-2601.patch \
    file://CVE-2022-3775.patch \
    file://loader-efi-chainloader-Simplify-the-loader-state.patch \
    file://commands-boot-Add-API-to-pass-context-to-loader.patch \
    file://CVE-2022-28736-loader-efi-chainloader-Use-grub_loader_set_ex.patch \
    ${@'file://0001-Disable-mfpmath-sse-as-well-when-SSE-is-disabled.patch' if d.getVar('GRUB_APPLY_OPENEULER_PATCHES') == '1' else ''} \
    ${@'file://0001-grub.d-10_linux.in-add-oe-s-kernel-name.patch' if d.getVar('GRUB_APPLY_OPENEULER_PATCHES') == '1' else ''} \
"

SRC_URI[sha256sum] = "b30919fa5be280417c17ac561bb1650f60cfb80cc6237fa1e2b6f56154cb9c91"

CVE_STATUS[CVE-2019-14865] = "not-applicable-platform: applies only to RHEL"
CVE_STATUS[CVE-2021-46705] = "not-applicable-platform: Applies only to SUSE"
CVE_STATUS[CVE-2023-4001]  = "not-applicable-platform: Applies only to RHEL/Fedora"
CVE_STATUS[CVE-2024-1048]  = "not-applicable-platform: Applies only to RHEL/Fedora"
CVE_STATUS[CVE-2023-4692]  = "cpe-incorrect: Fixed in version 2.12 already"
CVE_STATUS[CVE-2023-4693]  = "cpe-incorrect: Fixed in version 2.12 already"

GRUB_COMPATIBLE_HOST = '(x86_64.*|i.86.*|arm.*|aarch64.*|riscv.*)-(linux.*|freebsd.*)'
COMPATIBLE_HOST = "${GRUB_COMPATIBLE_HOST}"
# Grub doesn't support hard float toolchain and won't be able to forcefully
# disable it on some of the target CPUs. See 'configure.ac' for
# supported/unsupported CPUs in hardfp.
COMPATIBLE_HOST:armv7a = "${@'null' if bb.utils.contains('TUNE_CCARGS_MFLOAT', 'hard', True, False, d) else d.getVar('GRUB_COMPATIBLE_HOST')}"
COMPATIBLE_HOST:armv7ve = "${@'null' if bb.utils.contains('TUNE_CCARGS_MFLOAT', 'hard', True, False, d) else d.getVar('GRUB_COMPATIBLE_HOST')}"

python grub_clear_openeuler_patch_marker() {
    import os

    if d.getVar('GRUB_APPLY_OPENEULER_PATCHES') != "1":
        return

    marker = os.path.join(d.getVar('S'), '.grub-openeuler-patch-progress')
    try:
        os.remove(marker)
    except FileNotFoundError:
        pass
}

do_unpack[postfuncs] += "grub_clear_openeuler_patch_marker"

# The openEuler patch series is prepared by the RPM spec using the files
# below and expects them to exist before git-apply/patch runs.  Yocto does
# not run the spec %prep section, so prepare the source tree and apply the
# manifest-selected openEuler patch series in a do_patch prefunc.  The
# remaining yocto-poky patches are then applied by BitBake's normal do_patch.
#
# A progress marker makes do_patch idempotent when -f forces it to re-run
# without do_unpack: complete runs skip the series, interrupted runs resume
# after the last fully applied patch.  do_unpack clears the marker whenever
# a new source tree is unpacked.
python grub_prepare_openeuler_patch() {
    import os
    import re
    import shutil
    import subprocess

    if d.getVar('GRUB_APPLY_OPENEULER_PATCHES') != "1":
        return

    src_dir = d.getVar('S')
    repo = d.getVar('OPENEULER_DL_DIR')
    rev = d.getVar('SRCREV') or ''

    marker = os.path.join(src_dir, '.grub-openeuler-patch-progress')

    patch_index = os.path.join(repo, 'grub.patches')
    if not os.path.exists(patch_index):
        bb.fatal("grub: %s not found; cannot apply openEuler patches" % patch_index)

    with open(patch_index, encoding="utf-8") as f:
        entries = []
        for lineno, line in enumerate(f, 1):
            stripped = line.strip()
            if not stripped or stripped.startswith("#"):
                continue
            match = re.match(r'^Patch(\d+):\s+(.+?)\s*$', stripped)
            if not match:
                bb.fatal("grub: cannot parse %s:%d: %s" %
                         (patch_index, lineno, stripped))
            name = match.group(2).split("#", 1)[0].strip()
            if len(name) >= 2 and name[0] == name[-1] and name[0] in ('"', "'"):
                name = name[1:-1]
            if not name:
                bb.fatal("grub: empty patch filename in %s:%d" %
                         (patch_index, lineno))
            entries.append((int(match.group(1)), name))

    if not entries:
        bb.fatal("grub: no Patch entries found in %s" % patch_index)
    patches = [name for _, name in sorted(entries, key=lambda x: int(x[0]))]

    expected = d.getVar('GRUB_OPENEULER_EXPECTED_PATCH_COUNT') or ''
    if expected and len(patches) != int(expected):
        bb.fatal("grub: %s at baseline %s has %d patches, expected %s" %
                 (patch_index, rev, len(patches), expected))
    bb.note("openEuler grub2 patch set: baseline %s, %d patches" %
            (rev, len(patches)))

    applied = 0
    if os.path.exists(marker):
        with open(marker, encoding="utf-8") as f:
            state = f.read().split()
        if len(state) == 2 and state[0] == rev and state[1].isdigit():
            applied = min(int(state[1]), len(patches))

    if applied == len(patches):
        bb.note("All %d openEuler grub2 patches already applied for %s; skipping" %
                (len(patches), rev))
        return

    for src, dst in (
        ('gitignore', '.gitignore'),
        ('strtoull_test.c', 'grub-core/tests/strtoull_test.c'),
        ('bootstrap', 'bootstrap'),
        ('bootstrap.conf', 'bootstrap.conf'),
    ):
        shutil.copy2(os.path.join(repo, src), os.path.join(src_dir, dst))

    for info in ('docs/grub.info', 'docs/grub-dev.info'):
        try:
            os.remove(os.path.join(src_dir, info))
        except FileNotFoundError:
            pass

    for path in ('util/grub.d', 'include/grub/emu'):
        os.makedirs(os.path.join(src_dir, path), exist_ok=True)

    with open(os.path.join(src_dir, 'util/grub.d/.gitignore'), 'w') as f:
        f.write('![[:digit:]][[:digit:]]_*.in\n')
    with open(os.path.join(src_dir, 'util/.gitignore'), 'w') as f:
        f.write('!*.[[:digit:]]\n')
    with open(os.path.join(src_dir, 'include/grub/emu/.gitignore'), 'w') as f:
        f.write('!config.h\n')

    configure = os.path.join(src_dir, 'configure')
    if os.path.exists(configure):
        os.remove(configure)

    if applied:
        bb.note("Resuming openEuler grub2 patches after %d already applied patches" %
                applied)
    else:
        bb.note("Applying %d openEuler grub2 patches from %s" %
                (len(patches), patch_index))

    for index in range(applied, len(patches)):
        patch = patches[index]
        patch_path = os.path.join(repo, patch)
        if not os.path.exists(patch_path):
            bb.fatal("grub: openEuler patch %s is missing" % patch_path)
        check = subprocess.run(
            ['patch', '-p1', '--batch', '--forward', '--dry-run', '--silent',
             '--no-backup-if-mismatch', '-i', patch_path],
            cwd=src_dir, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True,
        )
        if check.returncode != 0:
            bb.fatal("grub: failed to apply openEuler patch %s:\n%s" %
                     (patch, check.stdout))
        result = subprocess.run(
            ['patch', '-p1', '--batch', '--forward', '--silent',
             '--no-backup-if-mismatch', '-i', patch_path],
            cwd=src_dir, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True,
        )
        if result.returncode != 0:
            bb.fatal("grub: failed to apply openEuler patch %s:\n%s" %
                     (patch, result.stdout))
        with open(marker, 'w', encoding='utf-8') as f:
            f.write('%s %d\n' % (rev, index + 1))
}

# The patch list is read from OPENEULER_DL_DIR at task time; make the
# manifest-selected revision part of do_patch's task signature.
do_patch[vardeps] += "SRCREV"
do_patch[prefuncs] += "grub_prepare_openeuler_patch"

do_configure:prepend() {
    # Remove in next version.
	# See: https://git.savannah.gnu.org/cgit/grub.git/commit/?id=b835601c7639ed1890f2d3db91900a8506011a8e
	echo "depends bli part_gpt" > ${S}/grub-core/extra_deps.lst
    # The openEuler patch series renames grub.texi to grub2.texi in the
    # generated documentation rules, as the RPM spec does in %prep.
    if [ "${GRUB_APPLY_OPENEULER_PATCHES}" = "1" ] && [ -f ${S}/docs/grub.texi ]; then
        cp -f ${S}/docs/grub.texi ${S}/docs/grub2.texi
    fi
}
