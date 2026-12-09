# reference: openbmc/recipes-core/os-release/os-release.bbappend

# WARNING!
#
# These modifications to os-release disable the bitbake parse
# cache (for the os-release recipe only).  Before copying
# and pasting into another recipe ensure it is understood
# what that means!

def get_oee_revision(d):
    import os
    import git

    # Locate yocto-meta-openeuler via the meta-openeuler layer dir (the
    # workspace layer being built) instead of OPENEULER_SP_DIR, which points
    # at the download cache and may not hold the layer repo. Mirrors
    # get_openeuler_epoch in openeuler.bbclass.
    layer_dir = d.getVar("LAYERDIR_openeuler")
    if layer_dir is None:
        raise ValueError("LAYERDIR_openeuler is not defined")
    repo_dir = os.path.dirname(layer_dir)

    repo = git.Repo(repo_dir)

    return repo.head.object.hexsha

# Use immediate variable expansion here.
# Other variable expansion syntax cannot triger os-release rebuild
# after yocto-meta-openeuler HEAD hexsha changed.
OEE_REVISION := "${@get_oee_revision(d)}"

# BUILD_ID defaults to DATETIME, which is excluded from the task hash:
# every build changed the os-release output without changing the hash and
# therefore created a new unihash and sstate object per build. Pin it to
# SOURCE_DATE_EPOCH (set once per session from the yocto-meta-openeuler
# commit in openeuler.bbclass) so the output only changes when the layer
# changes. Keep explicit BUILD_ID overrides and fall back to DATETIME when
# SOURCE_DATE_EPOCH is empty or the "0" placeholder.
def get_oee_build_id(d):
    configured = d.getVar("BUILD_ID", False)
    if configured and configured != "${DATETIME}":
        return d.getVar("BUILD_ID")

    source_date_epoch = d.getVar("SOURCE_DATE_EPOCH")
    if source_date_epoch and source_date_epoch != "0":
        return source_date_epoch

    return d.getVar("DATETIME")

BUILD_ID := "${@get_oee_build_id(d)}"

OS_RELEASE_FIELDS:append = " BUILD_ID OEE_REVISION"

# Ensure the git commands run every time bitbake is invoked.
BB_DONT_CACHE = "1"

ASSUME_PROVIDE_PKGS:${PN} = "openEuler-repos openEuler-release openEuler-gpg-keys"
