# this class contains global method and variables for openeuler embedded

## openeuler.bbclass is inherited after base.bbclass,
## some definitions in it can be overridden here

# When using the Clang compiler to build the target, we still employ
# GCC to compile native packages. The following settings reconfigure
# the toolchain-related parameters to enforce the use of the x86 GCC
# compiler for compilation
CC:toolchain-clang:class-native  = "${BUILD_CC}"
CXX:toolchain-clang:class-native =  "${BUILD_CXX}"
CPP:toolchain-clang:class-native = "${BUILD_CPP}"
CCLD:toolchain-clang:class-native = "${BUILD_CCLD}"
RANLIB:toolchain-clang:class-native = "${BUILD_RANLIB}"
AR:toolchain-clang:class-native = "${BUILD_AR}"
NM:toolchain-clang:class-native = "${BUILD_NM}"
OBJDUMP:toolchain-clang:class-native = "objdump"
OBJCOPY:toolchain-clang:class-native = "objcopy"
STRIP:toolchain-clang:class-native = "${BUILD_STRIP}"
STRINGS:toolchain-clang:class-native = "strings"
READELF:toolchain-clang:class-native = "readelf"
CPPFLAGS:toolchain-clang:class-native = "${BUILD_CPPFLAGS}"
CFLAGS:toolchain-clang:class-native = "${BUILD_CFLAGS}"
CXXFLAGS:toolchain-clang:class-native = "${BUILD_CXXFLAGS}"
LDFLAGS:toolchain-clang:class-native = "${BUILD_LDFLAGS}"
TOOLCHAIN:class-native = "gcc"

# Add OPENEULER_LOCAL_NAME to package information
# to facilitate later locating which source package
# the final installation package comes from
PKGDATA_VARS:append = " OPENEULER_LOCAL_NAME "

# return the workspace shared hash equivalence server address when it
# is reachable, else empty: the per-build auto server then works
# local-only. A static pointer to a dead socket would abort the build
# (the local server cannot connect its upstream).
def openeuler_hashserv_upstream(d):
    import os
    import socket
    path = os.path.join(d.getVar('OPENEULER_SP_DIR'), 'hashserve.sock')
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(1)
    try:
        sock.connect(path)
        return 'unix://' + path
    except OSError:
        return ''
    finally:
        sock.close()

# for openeuler embedded it is no need to create DL_DIR, here we use
# ${OPENEULER_DL_DIR} to represent download
# directory for each software package. ${OPENEULER_SP_DIR}/openeuler
# is already created, and OPENEULER_LOCAL_NAME will be created
# in openeuler_fetch or fetch
# Thus, overrides the definition in base.bbclass
do_fetch[dirs] = "${OPENEULER_SP_DIR}/openeuler"

# we can't use poky's original get_checksum_file_list in base.bbclass
# because of the src repo organization and special handling of DL_DIR
# here we override it with openeuler's implementation.
def openeuler_get_checksum_file_list(d):
    """ Get a list of files checksum in SRC_URI

    Returns the resolved local paths of all local file entries in
    SRC_URI (files in src repo will not be included) as a space-separated
    string
    """

    fetch = bb.fetch2.Fetch([], d, cache = False, localonly = True)

    dl_dir = d.getVar('OPENEULER_DL_DIR')
    filespath = d.getVar('FILESPATH')
    filelist = []
    for u in fetch.urls:
        if u.startswith("file://"):
            ud = fetch.ud[u]
            if ud:
                path = ud.decodedurl
                # Absolute paths are checked directly
                if path[0] == "/":
                    if os.path.exists(path) and not path.startswith(dl_dir):
                        filelist.append(path + ":True")
                    continue
                # Search FILESPATH via bb.utils.which() to avoid the
                # bb.utils.mkdirhier(DL_DIR/path) side-effect that occurs in
                # local.py:localpaths() when a file is not found in FILESPATH,
                # which would create empty subdirectories under DL_DIR (e.g.
                # DL_DIR/aclocal/).
                found = bb.utils.which(filespath, path) if filespath else ""
                if found and os.path.exists(found) and not found.startswith(dl_dir):
                    filelist.append(found + ":True")

    return " ".join(filelist)

do_fetch[file-checksums] += "${@openeuler_get_checksum_file_list(d)}"

# do_unpack does not depends on xz-native， avoid dependency loops
python() {
    all_depends = d.getVarFlag("do_unpack", "depends") or ''
    for dep in ['xz']:
        all_depends = all_depends.replace('%s-native:do_populate_sysroot' % dep, "")
    new_depends = all_depends
    d.setVarFlag("do_unpack", "depends", new_depends)
}


# use the the latest commit time output from git log of (yocto-meta-openeuler)
def get_openeuler_epoch(d):
    import subprocess
    import time

    # explicit override: pin the epoch for reproducible sstate output hashes
    epoch = d.getVar("OPENEULER_SOURCE_DATE_EPOCH")
    if epoch:
        return int(epoch)

    # get the .git dir of yocto-meta-openeuler
    gitpath = d.getVar("LAYERDIR_openeuler")
    if gitpath is not None:
        gitpath += "/../.git"
    else:
        # Handle the case when LAYERDIR_openeuler is not defined
        raise ValueError("LAYERDIR_openeuler is not defined")

    try:
        # run git -c log.showSignature=false --git-dir <path-to-yocto-meta-openeuler-git> log -1 --pretty=%ct
        p = subprocess.run(['git', '-c', 'log.showSignature=false', '--git-dir', gitpath, 'log', '-1', '--pretty=%ct'],
                           check=True, stdout=subprocess.PIPE)

        return int(p.stdout.decode('utf-8'))

    except subprocess.CalledProcessError as e:
        # Log the error and fallback to current time
        bb.warn("Error running git command: %s" % str(e))
        return int(time.time())

    except Exception as e:
        # Handle other exceptions
        bb.warn("An unexpected error occurred: %s" % str(e))
        return int(time.time())

# Reproducible builds: the deployed SDE is the source revision epoch
# (the yocto-meta-openeuler commit time, or OPENEULER_SOURCE_DATE_EPOCH
# when set), not the mtime of the unpacked sources, so unpack/checkout
# timestamps cannot change the task output hash.
python create_source_date_epoch_stamp() {
    epoch = d.getVar('SOURCE_DATE_EPOCH')
    if not epoch or epoch == '0':
        epoch = oe.reproducible.get_source_date_epoch(d, d.getVar('S'))
    oe.reproducible.epochfile_write(int(epoch), d.getVar('SDE_FILE'), d)
}

# do_package hashes file timestamps clamped to SOURCE_DATE_EPOCH
# (oe.sstatesig.OEOuthashBasic). Files older than the epoch keep their
# own mtime, so mtimes inherited from reused sources or workdirs would
# still change the output hash. Pin every installed file to the epoch
# before packaging.
openeuler_fix_package_mtimes() {
    if [ -d "${D}" ] && [ -n "${SOURCE_DATE_EPOCH}" ] && [ "${SOURCE_DATE_EPOCH}" != "0" ]; then
        find "${D}" -exec touch -h -d "@${SOURCE_DATE_EPOCH}" {} +
    fi
}
do_package[prefuncs] += "openeuler_fix_package_mtimes"

# src_uri_set is used to remove some URLs from SRC_URI through
# OPENEULER_SRC_URI_REMOVE, because we don't want to download from
# these URLs
# this anonymous function is executed before any task
python src_uri_set() {
    src_uri = d.getVar('SRC_URI')
    remove_list_str = d.getVar('OPENEULER_SRC_URI_REMOVE')
    local_name = d.getVar('OPENEULER_LOCAL_NAME')

    # if software recipe is not in manifest.yaml, we will skip the handling of
    # OPENEULER_SRC_URI_REMOVE and it also means the software recipe is not
    # adapted in openEuler, use original fetch
    manifest_list = d.getVar("MANIFEST_LIST")
    if manifest_list is None:
        return

    # All recipes that name a manifest repository in OPENEULER_REPO_NAMES share
    # the repo checkout under ${OPENEULER_SP_DIR}/openeuler/<repo>.
    # do_openeuler_fetch mutates that checkout (git fetch + git checkout) while
    # holding <repo>/file.lock, but the standard file:// do_unpack of ANOTHER
    # recipe copies the very same directory without taking the lock and can
    # observe the checkout mid-rewrite (e.g. cp fails with return value 1 when
    # a file git is replacing disappears for a moment). Give do_unpack the
    # same per-repo lock files so bitbake serializes unpack against fetch.
    # Paths are sorted so every task acquires them in the same order and
    # lock ordering deadlocks cannot happen.
    import os
    repo_locks = []
    for repo_name in (d.getVar('OPENEULER_REPO_NAMES') or '').split():
        if repo_name in manifest_list:
            repo_locks.append(os.path.join(d.getVar('OPENEULER_SP_DIR'),
                                           'openeuler', repo_name, 'file.lock'))
    if repo_locks:
        d.setVarFlag('do_unpack', 'lockfiles', ' '.join(sorted(repo_locks)))

    # oee-archive.bbclass is included, it must be adated for openeuler
    # so need to process the SRC_URI
    if d.getVar("OEE_ARCHIVE_DIR"):
        local_name = "oee_archive"

    if not local_name or local_name not in manifest_list:
        return

    # Register manifest.yaml as a parse-cache dependency for this recipe.
    # When manifest.yaml changes (any entry), bitbake will re-parse all
    # recipes that called mark_dependency, ensuring SRCREV stays current.
    manifest_dir = d.getVar("MANIFEST_DIR")
    if manifest_dir:
        bb.parse.mark_dependency(d, manifest_dir)

    # handle the SRC_URI for openeuler adapted recipes
    if  src_uri and remove_list_str:
        uri_list = src_uri.split()
        remove_items = remove_list_str.split()

        updated_uri_list = [uri for uri in uri_list if not any(uri.strip().startswith(item.strip()) for item in remove_items)]
        updated_src_uri = ' '.join(updated_uri_list)

        d.setVar('SRC_URI', updated_src_uri)

    # set SRCREV, if SRCREV changed because of the corresponding changes in manifest.yaml,
    # do_fetch will re-run
    d.setVar('SRCREV', manifest_list[local_name]['version'])
}

addhandler src_uri_set
# this event needs to run before the anonymous function defined base.bbclass,
# and after the set_openeuler_variable event defined in openeuler_source.bbclass
src_uri_set[eventmask] = "bb.event.RecipePostKeyExpansion"


# call "do_openeuler_fetch" at the beginning of do_fetch,
# it will fetch software packages, the related patches and other files
# from openeuler's gitee repo.
# if success,  other part of base_do_fetch will skip download as
# files are already downloaded by do_openeuler_fetch
python base_do_fetch:prepend() {
    bb.build.exec_func("do_openeuler_fetch", d)
}

# fetch software packages from openeuler's repos first,
# if failed, go to the original do_fetch defined in
# base.bbclass
python do_openeuler_fetch() {
    import os
    import shutil
    import git
    from git import GitError

    # for fake recipes without SRC_URI pass
    src_uri = (d.getVar('SRC_URI') or "").split()
    if len(src_uri) == 0:
        return

    if d.getVar('OPENEULER_FETCH') == "disable":
        return

    def openeuler_fetch(d, repo_name):
        # get source directory where to download
        src_dir = os.path.join(d.getVar('OPENEULER_SP_DIR'), 'openeuler')
        # local download path
        repo_dir = os.path.join(src_dir, repo_name)

        try:
            # determine whether the variable MANIFEST_DIR is None
            if d.getVar("MANIFEST_DIR") is not None and os.path.exists(d.getVar("MANIFEST_DIR")):
                manifest_list = d.getVar("MANIFEST_LIST")
                if repo_name in manifest_list:
                    repo_item = manifest_list[repo_name]
                    download_repo(d, repo_dir, repo_item['remote_url'], repo_item['version'])
            else:
                bb.fatal("openEuler Embedded build need manifest.yaml")
        except GitError as e:
            bb.fatal("could not find or init gitee repository %s because %s" % (repo_name, str(e)))
        except Exception as e:
            bb.fatal("do_openeuler_fetch failed: OPENEULER_DL_DIR %s OPENEULER_LOCAL_NAME %s exception %s" % (src_dir, repo_name, str(e)))

    repo_list = d.getVar("OPENEULER_REPO_NAMES").split()
    for repo_name in repo_list:
        # download code from openEuler
        if repo_name == "oee_archive":
            continue
        openeuler_fetch(d, repo_name)
}

def init_repo_dir(repo_dir):
    import git

    repo = git.Repo.init(repo_dir)

    with repo.config_writer() as wr:
        wr.set_value('http', 'sslverify', 'false').release()
    return repo

# init repo in repo_dir from manifest file
def download_repo(d, repo_dir, repo_url ,version = None):
    import os
    import git
    from git import GitCommandError
    import subprocess
    import re

    def sync_repo_from_cache(d, repo_dir):
        base_name = os.path.basename(repo_dir)
        cache_repo_dir = os.path.join(d.getVar('CACHE_SRC_DIR'), base_name)
        if os.path.exists(cache_repo_dir):
            subprocess.run(f"rsync -a {cache_repo_dir}/ {repo_dir}/", shell=True)

    lock_file = os.path.join(repo_dir, "file.lock")
    lf = bb.utils.lockfile(lock_file, block=True)

    # note: bb.utils.lockfile will mkdir directory if not exists
    dir_list = os.listdir(repo_dir)
    if len(dir_list) ==1 and dir_list[0] == "file.lock":
        # here we sync repo from cache, note when repo is not exist we sync
        if d.getVar('CACHE_SRC_DIR'):
            sync_repo_from_cache(d, repo_dir)

    repo = init_repo_dir(repo_dir)
    remote = next((r for r in repo.remotes
               if r.url.rstrip(".git") == repo_url.rstrip(".git")), None)
    if remote is None:
        # if upstream remote exists but URL is different, delete it and add new one
        existing = next((r for r in repo.remotes if r.name == "upstream"), None)
        if existing:
            repo.delete_remote(existing)
        remote = repo.create_remote("upstream", repo_url)

    # the function is used to download large file in repo
    def lfs_download(repo_dir, remote_name, version):
        res = subprocess.run(f"git lfs fetch {remote_name} {version}",
                            shell=True,
                            cwd=repo_dir,
                            encoding="utf-8",
                            stderr=subprocess.PIPE)
        if res.returncode != 0:
            bb.fatal(res.stderr)
        res = subprocess.run(f"git lfs checkout {version}",
                            shell=True,
                            cwd=repo_dir,
                            encoding="utf-8",
                            stderr=subprocess.PIPE)
        if res.returncode != 0:
            bb.fatal(res.stderr)

    try:
        # if get commit version, just return
        repo.commit(version)
    except:
        bb.debug(1, 'commit does not exist, shallow fetch: ' + version)
        remote.fetch(version, depth=1)

    # Only check out when the working tree is not already at the target
    # version. Multiple recipes share one source repo directory via
    # OPENEULER_LOCAL_NAME: their do_fetch tasks serialize on file.lock,
    # but do_unpack of one recipe copies the shared directory while
    # another recipe's do_fetch may still be running. An unconditional
    # checkout re-checks-out the same commit for every recipe (rewriting
    # the tree/index) and races those concurrent copies, making
    # "cp -fpPRH <repo_dir> ." fail intermittently right after any
    # manifest pin bump. Skipping the no-op checkout removes the rewrite
    # and with it the race window.
    try:
        # repo.head.commit raises ValueError on an unborn HEAD: a repo
        # freshly fetched by SHA (remote.fetch(version, depth=1)) has the
        # commit object but no branch ref yet. Treat that as "not at
        # version" so the checkout below populates it, as the previous
        # unconditional checkout did.
        try:
            at_version = repo.head.is_valid() and str(repo.head.commit) == version
        except Exception:
            at_version = False
        if not at_version:
            repo.git.checkout(version)
    except Exception as e:
        bb.fatal("checkout %s to version %s failed: %s" % (repo_dir, version, str(e)))

    def has_lfs(repo_dir):
        attrs_path = os.path.join(repo_dir, ".gitattributes")
        if not os.path.exists(attrs_path):
            return False
        with open(attrs_path) as f:
            return "filter=lfs" in f.read()

    if has_lfs(repo_dir):
        lfs_download(repo_dir=repo_dir, remote_name=remote.name, version=version)

    bb.utils.unlockfile(lf)


# store YAML data within MANIFEST_LIST variable
addhandler parse_manifest
python parse_manifest() {
    import yaml
    import os

    manifest_yaml = d.getVar("MANIFEST_DIR")
    if not manifest_yaml or not os.path.exists(manifest_yaml):
        bb.warn("parse_manifest: MANIFEST_DIR not set or not found: %s" % manifest_yaml)
        return

    with open(manifest_yaml, 'r', encoding="utf-8") as f:
        # Use SafeLoader to prevent arbitrary Python object instantiation
        data = yaml.load(f.read(), Loader=yaml.SafeLoader)

    d.setVar('MANIFEST_LIST', data['manifest_list'])
    # ConfigParsed fires exactly once per BitBake session, so this git
    # subprocess runs only once regardless of how many recipes are parsed.
    # get_openeuler_epoch uses --git-dir (not git -C), so it is immune to
    # the GIT_DIR environment variable injected by BitBake's git fetcher.
    d.setVar('SOURCE_DATE_EPOCH', str(get_openeuler_epoch(d)))
}
parse_manifest[eventmask] = "bb.event.ConfigParsed"

python do_openeuler_clean() {
    import os

    def remove_lock(dir):
        lock_file = os.path.join(dir, "file.lock")
        try:
            os.remove(lock_file)
            return True
        except FileNotFoundError:
            return True
        except:
            return False

    src_dir = os.path.join(d.getVar('OPENEULER_SP_DIR'), 'openeuler')
    repo_name = d.getVar("OPENEULER_LOCAL_NAME")
    repo_dir = os.path.join(src_dir, repo_name)
    remove_lock(repo_dir)
}

addtask do_openeuler_clean before do_clean

# OEBridge is designed to seamlessly integrate openEuler Embedded with the Euler
# northbound ecosystem. This enables openEuler Embedded to install server software
# packages via DNF, significantly reducing development complexity and simplifying
# software adaptation.
inherit ${@bb.utils.contains('DISTRO_FEATURES', 'oebridge', 'oebridge', '', d)}
