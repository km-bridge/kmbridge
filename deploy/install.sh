#!/bin/sh
# SPDX-License-Identifier: MIT
#
# KMBridge installer for Linux: x86-64, ARM64 and 32-bit ARM, from servers and Raspberry Pi to routers.
#
#   curl -fsSL https://kmbridge.net/install.sh | sh
#   wget -qO- https://kmbridge.net/install.sh | sh -s -- --prefix /mnt/usb/kmbridge
#
# The program goes to <prefix>/bin/kmbridge (the file online updates replace) and its data to <prefix>/configs.
# A service is registered with the init system found on the machine. Run the script again to repair or update;
# a newer version installed from the web UI is kept unless --force is given.
#
# Written for POSIX sh (dash, busybox ash): the whole script is functions and the last line calls main,
# so a download cut short runs nothing.

KMB_DL_BASE="https://dl.kmbridge.net/releases"
KMB_GH_BASE="https://github.com/km-bridge/kmbridge/releases"
KMB_SERVICE="kmbridge"
KMB_MIN_FREE_KB=40000
KMB_MARK="# kmbridge"

usage() {
    cat <<'EOF'
KMBridge installer

Usage: install.sh [options]

  --prefix DIR       install into DIR (program in DIR/bin, data in DIR/configs); chosen automatically otherwise
  --version X.Y.Z    install this version (default: the latest release)
  --web-port N       port of the web UI (default: the one of the earlier install, else 8080)
  --init NAME        service manager to use instead of the detected one:
                     systemd, procd, openrc, supervisor, sysv, rcs, entware, merlin, rclocal, none
  --mirror NAME      where to download from: auto (default), dl (dl.kmbridge.net), github
  --base-url URL     download from a mirror of the release directory (URL/<version>/ and URL/latest/)
  --install-deps     install missing tools with the package manager (opkg, apt-get, apk, dnf, yum)
  --force            replace the installed program even when it is newer
  --no-start         install and register the service, but do not start it
  --dry-run          show what would be done and change nothing
  --uninstall        stop and remove KMBridge, keep the data in DIR/configs
  --purge            like --uninstall, and delete the data too
  -h, --help         show this help
EOF
}

say() { printf 'kmbridge: %s\n' "$*"; }
warn() { printf 'kmbridge: warning: %s\n' "$*" >&2; }
die() {
    printf 'kmbridge: error: %s\n' "$*" >&2
    cleanup_staging
    exit 1
}

# ---------------------------------------------------------------------------
# Capability sniffing: `command -v`, falling back to `type`, `which`, then a walk over PATH
# (some router shells are built without the `command` builtin).
# ---------------------------------------------------------------------------

init_has() {
    if command -v sh > /dev/null 2>&1; then
        KMB_HAS_MODE="command"
    elif type sh > /dev/null 2>&1; then
        KMB_HAS_MODE="type"
    elif which sh > /dev/null 2>&1; then
        KMB_HAS_MODE="which"
    else
        KMB_HAS_MODE="path"
    fi
}

has() {
    case "$KMB_HAS_MODE" in
        command) command -v "$1" > /dev/null 2>&1 ;;
        type) type "$1" > /dev/null 2>&1 ;;
        which) which "$1" > /dev/null 2>&1 ;;
        *) has_in_path "$1" ;;
    esac
}

has_in_path() {
    _hp_ifs="$IFS"
    IFS=:
    for _hp_dir in $PATH; do
        if [ -x "$_hp_dir/$1" ]; then
            IFS="$_hp_ifs"
            return 0
        fi
    done
    IFS="$_hp_ifs"
    return 1
}

# Entware keeps its tools in /opt/bin and /opt/sbin, which non-login shells often leave out of PATH.
extend_path() {
    for _ep_dir in /opt/bin /opt/sbin /usr/local/bin /usr/local/sbin /usr/sbin /sbin; do
        [ -d "$_ep_dir" ] || continue
        case ":$PATH:" in
            *":$_ep_dir:"*) ;;
            *) PATH="$PATH:$_ep_dir" ;;
        esac
    done
    export PATH
}

current_uid() {
    if has id; then
        id -u
    else
        sed -n 's/^Uid:[[:space:]]*\([0-9]*\).*/\1/p' /proc/self/status 2> /dev/null
    fi
}

# ---------------------------------------------------------------------------
# Platform
# ---------------------------------------------------------------------------

detect_arch() {
    [ "$(uname -s)" = Linux ] || die "only Linux is supported (this is $(uname -s))"
    KMB_BEST_EFFORT=""
    _da_m="$(uname -m)"
    case "$_da_m" in
        x86_64 | amd64) KMB_TAG=amd64 ;;
        aarch64 | arm64) KMB_TAG=arm64 ;;
        aarch64_be | arm*b) die "big-endian ARM ($_da_m) is not supported" ;;
        armv5*) KMB_TAG=arm ;;
        armv6* | armv7* | armv8l | arm)
            KMB_TAG=arm
            KMB_BEST_EFFORT=1
            ;;
        *) die "this processor ($_da_m) is not supported; KMBridge runs on x86-64, ARM64 and 32-bit ARM" ;;
    esac
}

is_asuswrt() {
    [ -d /jffs ] && has nvram && nvram get productid > /dev/null 2>&1
}

is_openwrt() {
    [ -f /etc/openwrt_release ] && [ -f /etc/rc.common ]
}

is_haos() {
    [ -f /etc/os-release ] && grep -q '^ID=haos' /etc/os-release
}

has_entware() {
    [ -x /opt/etc/init.d/rc.unslung ] && [ -x /opt/bin/opkg ]
}

# Mount point, type and options of the file system holding $1 (the longest matching entry in /proc/mounts).
fs_of() {
    KMB_FS_MNT=""
    KMB_FS_TYPE=""
    KMB_FS_OPTS=""
    [ -r /proc/mounts ] || return 1
    while read -r _fo_dev _fo_mnt _fo_type _fo_opts _fo_rest; do
        case "$1" in
            "$_fo_mnt" | "$_fo_mnt"/*) ;;
            *) [ "$_fo_mnt" = / ] || continue ;;
        esac
        if [ ${#_fo_mnt} -ge ${#KMB_FS_MNT} ]; then
            KMB_FS_MNT="$_fo_mnt"
            KMB_FS_TYPE="$_fo_type"
            KMB_FS_OPTS="$_fo_opts"
        fi
    done < /proc/mounts
    [ -n "$KMB_FS_MNT" ]
}

# Root passes busybox's `test -w` even on a read-only file system, so a directory is tried for real.
can_write() {
    if [ -d "$1" ]; then
        _cw_probe="$1/.kmbridge-probe.$$"
        (: > "$_cw_probe") 2> /dev/null || return 1
        rm -f "$_cw_probe"
    else
        [ -f "$1" ] && [ -w "$1" ] && can_write "$(dirname "$1")"
    fi
}

# The deepest directory of $1 that exists.
existing_ancestor() {
    _ea_dir="$1"
    while [ ! -d "$_ea_dir" ]; do
        _ea_dir="$(dirname "$_ea_dir")"
    done
    printf '%s\n' "$_ea_dir"
}

free_kb() {
    _fk_out="$(df -Pk "$1" 2> /dev/null || df -k "$1" 2> /dev/null)" || return 1
    printf '%s\n' "$_fk_out" | sed -n '$p' | {
        read -r _fk_a _fk_b _fk_c _fk_d _fk_e _fk_f
        if [ -n "$_fk_f" ]; then printf '%s\n' "$_fk_d"; else printf '%s\n' "$_fk_c"; fi
    }
}

# A place survives a reboot, can be written to and has room for the program, an update and a backup.
usable_prefix() {
    _up_base="$(cd "$(existing_ancestor "$1")" && pwd -P)" || return 1
    [ -z "$KMB_IS_ROOT" ] || can_write "$_up_base" || return 1
    fs_of "$_up_base" || return 1
    case "$KMB_FS_TYPE" in
        tmpfs | ramfs | squashfs | iso9660 | proc | sysfs) return 1 ;;
    esac
    case ",$KMB_FS_OPTS," in
        *,ro,*) return 1 ;;
    esac
    _up_free="$(free_kb "$_up_base")"
    [ -n "$_up_free" ] && [ "$_up_free" -ge "$KMB_MIN_FREE_KB" ] 2> /dev/null
}

usb_mounts() {
    for _um_dir in /tmp/mnt/* /mnt/* /media/*; do
        [ -d "$_um_dir" ] || continue
        fs_of "$_um_dir" || continue
        [ "$KMB_FS_MNT" = "$_um_dir" ] && printf '%s\n' "$_um_dir"
    done
}

# An earlier run of this script: its install.conf, kept by --uninstall next to the data.
find_installed_prefix() {
    for _fi_dir in /opt/kmbridge /usr/local/kmbridge /jffs/kmbridge $(usb_mounts | sed 's|$|/kmbridge|'); do
        if [ -f "$_fi_dir/install.conf" ]; then
            printf '%s\n' "$_fi_dir"
            return 0
        fi
    done
    return 1
}

choose_prefix() {
    if [ -n "$KMB_PREFIX" ]; then
        usable_prefix "$KMB_PREFIX" \
            || warn "$KMB_PREFIX may not survive a reboot or may have less than $((KMB_MIN_FREE_KB / 1000)) MB free"
        return 0
    fi
    if KMB_PREFIX="$(find_installed_prefix)"; then
        return 0
    fi
    KMB_PREFIX=""
    # Routers: Entware's /opt lives on the USB disk; flash (/jffs, the OpenWrt overlay) is small and wears out.
    if is_asuswrt; then
        _cp_list="$(has_entware && echo /opt/kmbridge) $(usb_mounts | sed 's|$|/kmbridge|')"
    elif is_openwrt; then
        _cp_list="$(usb_mounts | sed 's|$|/kmbridge|') /opt/kmbridge"
    else
        _cp_list="/opt/kmbridge /usr/local/kmbridge $(usb_mounts | sed 's|$|/kmbridge|')"
    fi
    for _cp_dir in $_cp_list; do
        if usable_prefix "$_cp_dir"; then
            KMB_PREFIX="$_cp_dir"
            return 0
        fi
    done
    die "found no writable place that survives a reboot and has $((KMB_MIN_FREE_KB / 1000)) MB free; tried: $_cp_list
       pass one with --prefix (on a router, a USB disk)"
}

# An earlier KNX HomeKit / Matter bridge started by the device firmware (ABB IP Router and similar) is
# migrated with a transition package uploaded in its own web UI; installing next to it would leave two
# programs fighting over the KNX interface and the ports.
check_legacy_layout() {
    [ -z "$KMB_FORCE" ] || return 0
    for _cl_base in /usr/local/homekit/knx-homekit /usr/local/matter/knx-matter-bridge; do
        if [ -L "$_cl_base" ]; then
            die "KMBridge already runs from $(dirname "$_cl_base"), started by the device firmware; update it from its web UI"
        elif [ -e "$_cl_base" ]; then
            die "an earlier KNX bridge is installed at $_cl_base; it moves to KMBridge with a transition
       package uploaded in its own web UI, not with this script (--force installs alongside it anyway)"
        fi
    done
}

# ---------------------------------------------------------------------------
# Init system
# ---------------------------------------------------------------------------

supervisor_conf_dir() {
    for _sc_dir in /etc/supervisor/conf.d /etc/supervisord.d /etc/supervisor.d; do
        if [ -d "$_sc_dir" ]; then
            printf '%s\n' "$_sc_dir"
            return 0
        fi
    done
    return 1
}

rc_local_file() {
    for _rl_file in /etc/rc.local /etc/rc.d/rc.local; do
        if can_write "$_rl_file"; then
            printf '%s\n' "$_rl_file"
            return 0
        fi
    done
    return 1
}

# Busybox-style init: /etc/init.d/rcS runs every /etc/init.d/S??* at boot.
has_rcs() {
    [ -f /etc/init.d/rcS ] && can_write /etc/init.d && grep -q -e 'S??\*' -e 'S\[0-9\]' /etc/init.d/rcS 2> /dev/null
}

detect_init() {
    if [ -d /run/systemd/system ] && has systemctl; then
        echo systemd
    elif is_openwrt; then
        echo procd
    elif is_asuswrt; then
        if has_entware; then echo entware; else echo merlin; fi
    elif [ -x /sbin/openrc-run ] && has rc-update; then
        echo openrc
    elif has supervisorctl && supervisor_conf_dir > /dev/null; then
        echo supervisor
    elif has_entware; then
        echo entware
    elif can_write /etc/init.d && { has update-rc.d || has chkconfig; }; then
        echo sysv
    elif has_rcs; then
        echo rcs
    elif rc_local_file > /dev/null; then
        echo rclocal
    else
        echo none
    fi
}

# Where the service is registered: checked before anything is downloaded, so an immutable system (its /etc
# read-only) is turned away before it is left with a program that nothing starts.
service_target() {
    case "$1" in
        systemd) echo /etc/systemd/system ;;
        procd | openrc | sysv | rcs) echo /etc/init.d ;;
        entware) echo /opt/etc/init.d ;;
        merlin) echo /jffs ;;
        supervisor) supervisor_conf_dir ;;
        rclocal) rc_local_file ;;
    esac
}

# The init systems below restart the program themselves; the others start kmbridge-run, which does.
init_supervises() {
    case "$1" in
        systemd | procd | openrc | supervisor) return 0 ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# Tools: download, checksum, unpack
# ---------------------------------------------------------------------------

# OpenWrt 25 moved from opkg to apk but kept its own package names.
package_manager() {
    if [ -x /opt/bin/opkg ] && is_asuswrt; then
        echo entware
    elif has opkg; then
        if has_entware; then echo entware; else echo opkg; fi
    elif has apk && is_openwrt; then
        echo openwrt-apk
    elif has apt-get; then
        echo apt-get
    elif has apk; then
        echo apk
    elif has dnf; then
        echo dnf
    elif has yum; then
        echo yum
    fi
}

# Package names for a missing tool, per package manager.
package_for() {
    case "$1:$2" in
        *:downloader) echo curl ;;
        opkg:sha256 | entware:sha256 | openwrt-apk:sha256) echo coreutils-sha256sum ;;
        *:sha256) echo coreutils ;;
        *:tar) echo tar ;;
        *:gzip) echo gzip ;;
        opkg:certs | entware:certs | openwrt-apk:certs) echo ca-bundle ;;
        *:certs) echo ca-certificates ;;
    esac
}

install_command() {
    case "$1" in
        entware) echo "/opt/bin/opkg update && /opt/bin/opkg install $2" ;;
        opkg) echo "opkg update && opkg install $2" ;;
        openwrt-apk) echo "apk update && apk add $2" ;;
        apt-get) echo "apt-get update && apt-get install -y $2" ;;
        apk) echo "apk add $2" ;;
        dnf) echo "dnf install -y $2" ;;
        yum) echo "yum install -y $2" ;;
    esac
}

detect_tools() {
    KMB_DOWNLOADERS=""
    for _dt_tool in curl wget uclient-fetch; do
        has "$_dt_tool" && KMB_DOWNLOADERS="$KMB_DOWNLOADERS $_dt_tool"
    done
    if [ -z "$KMB_DOWNLOADERS" ] && has busybox && busybox wget --help > /dev/null 2>&1; then
        KMB_DOWNLOADERS=" busybox-wget"
    fi
    KMB_HASHER=""
    for _dt_tool in sha256sum shasum openssl; do
        if has "$_dt_tool"; then
            KMB_HASHER="$_dt_tool"
            break
        fi
    done
    if [ -z "$KMB_HASHER" ] && has busybox && busybox sha256sum /dev/null > /dev/null 2>&1; then
        KMB_HASHER="busybox"
    fi
    KMB_MISSING=""
    [ -n "$KMB_DOWNLOADERS" ] || KMB_MISSING="$KMB_MISSING downloader"
    [ -n "$KMB_HASHER" ] || KMB_MISSING="$KMB_MISSING sha256"
    has tar || has busybox || KMB_MISSING="$KMB_MISSING tar"
    has gzip || has busybox || tar --help 2>&1 | grep -q BusyBox || KMB_MISSING="$KMB_MISSING gzip"
}

# Missing tools: print how to install them, or install them with --install-deps.
resolve_missing_tools() {
    [ -n "$KMB_MISSING" ] || return 0
    KMB_PM="$(package_manager)"
    _rm_pkgs=""
    _rm_names=""
    for _rm_need in $KMB_MISSING; do
        _rm_pkgs="$_rm_pkgs $(package_for "$KMB_PM" "$_rm_need")"
        case "$_rm_need" in
            downloader) _rm_names="$_rm_names, curl or wget" ;;
            sha256) _rm_names="$_rm_names, sha256sum" ;;
            *) _rm_names="$_rm_names, $_rm_need" ;;
        esac
    done
    # shellcheck disable=SC2086,SC2116 # squeeze the spaces between package names
    _rm_pkgs="$(echo $_rm_pkgs)"
    _rm_names="${_rm_names#, }"
    if [ -z "$KMB_PM" ]; then
        die "missing tools: $_rm_names; install them and run again"
    fi
    _rm_cmd="$(install_command "$KMB_PM" "$_rm_pkgs")"
    if [ -z "$KMB_INSTALL_DEPS" ]; then
        die "missing tools: $_rm_names
       install them with:  $_rm_cmd
       or run this script again with --install-deps"
    fi
    say "installing $_rm_pkgs"
    sh -c "$_rm_cmd" || die "installing $_rm_pkgs failed"
    detect_tools
    [ -z "$KMB_MISSING" ] || die "still missing after installing $_rm_pkgs:$KMB_MISSING"
}

fetch() {
    for _fe_tool in $KMB_DOWNLOADERS; do
        case "$_fe_tool" in
            curl) curl -fsSL --retry 2 --connect-timeout 15 -o "$2" "$1" 2> /dev/null && return 0 ;;
            wget) wget -q -T 30 -O "$2" "$1" 2> /dev/null && return 0 ;;
            uclient-fetch) uclient-fetch -q -T 30 -O "$2" "$1" 2> /dev/null && return 0 ;;
            busybox-wget) busybox wget -q -T 30 -O "$2" "$1" 2> /dev/null && return 0 ;;
        esac
        rm -f "$2"
    done
    return 1
}

sha256_of() {
    # shellcheck disable=SC2046 # split the tool's output into fields; the first is the checksum
    case "$KMB_HASHER" in
        sha256sum) set -- $(sha256sum "$1") ;;
        shasum) set -- $(shasum -a 256 "$1") ;;
        openssl) set -- $(openssl dgst -sha256 -r "$1") ;;
        busybox) set -- $(busybox sha256sum "$1") ;;
        *) return 1 ;;
    esac
    printf '%s\n' "$1"
}

# Unpack member $3 of the gzip tarball $1 into directory $2: tar's own gzip first, then a pipe from gzip,
# then the same through busybox.
unpack() {
    for _un_way in tar-z gzip-pipe busybox-tar-z busybox-gzip-pipe; do
        rm -f "$2/$3"
        case "$_un_way" in
            tar-z) has tar && (cd "$2" && tar -xzf "$1" "$3") > /dev/null 2>&1 ;;
            gzip-pipe) has gzip && has tar && (cd "$2" && gzip -dc "$1" | tar -xf - "$3") > /dev/null 2>&1 ;;
            busybox-tar-z) has busybox && (cd "$2" && busybox tar -xzf "$1" "$3") > /dev/null 2>&1 ;;
            busybox-gzip-pipe) has busybox && (cd "$2" && busybox gzip -dc "$1" | busybox tar -xf - "$3") > /dev/null 2>&1 ;;
        esac
        [ -f "$2/$3" ] && return 0
    done
    return 1
}

# ---------------------------------------------------------------------------
# Release lookup
# ---------------------------------------------------------------------------

mirror_list() {
    if [ -n "$KMB_BASE_URL" ]; then
        echo custom
        return
    fi
    case "$KMB_MIRROR" in
        auto) echo "dl github" ;;
        dl | github) echo "$KMB_MIRROR" ;;
        *) die "unknown mirror $KMB_MIRROR (auto, dl or github)" ;;
    esac
}

sums_url() {
    case "$1" in
        dl) echo "$KMB_DL_BASE/$2/SHA256SUMS" ;;
        custom) echo "${KMB_BASE_URL%/}/$2/SHA256SUMS" ;;
        github)
            if [ "$2" = latest ]; then
                echo "$KMB_GH_BASE/latest/download/SHA256SUMS"
            else
                echo "$KMB_GH_BASE/download/v$2/SHA256SUMS"
            fi
            ;;
    esac
}

source_name() {
    case "$1" in
        dl) echo dl.kmbridge.net ;;
        github) echo github.com ;;
        custom) echo "$KMB_BASE_URL" ;;
    esac
}

file_url() {
    case "$1" in
        dl) echo "$KMB_DL_BASE/$2/$3" ;;
        custom) echo "${KMB_BASE_URL%/}/$2/$3" ;;
        github) echo "$KMB_GH_BASE/download/v$2/$3" ;;
    esac
}

# Find the release: its SHA256SUMS names the version, the file for this platform and its checksum.
resolve_release() {
    _rr_want="${KMB_VERSION:-latest}"
    _rr_listed=""
    for KMB_SOURCE in $(mirror_list); do
        if fetch "$(sums_url "$KMB_SOURCE" "$_rr_want")" "$KMB_STAGE/SHA256SUMS"; then
            _rr_listed=1
            _rr_line="$(grep "  kmbridge-[0-9]*\.[0-9]*\.[0-9]*-linux-$KMB_TAG\.tar\.gz\$" "$KMB_STAGE/SHA256SUMS" | sed -n '1p')"
            if [ -z "$_rr_line" ]; then
                warn "the release list from $(source_name "$KMB_SOURCE") has no file for linux-$KMB_TAG"
                continue
            fi
            KMB_SHA="${_rr_line%% *}"
            KMB_FILE="${_rr_line##* }"
            KMB_REL_VERSION="$(printf '%s\n' "$KMB_FILE" | sed -n "s/^kmbridge-\([0-9.]*\)-linux-$KMB_TAG\.tar\.gz\$/\1/p")"
            if [ -n "$KMB_VERSION" ] && [ "$KMB_REL_VERSION" != "$KMB_VERSION" ]; then
                warn "$(source_name "$KMB_SOURCE") lists $KMB_REL_VERSION, not $KMB_VERSION"
                continue
            fi
            return 0
        fi
        warn "cannot reach $(sums_url "$KMB_SOURCE" "$_rr_want")"
    done
    if [ -n "$_rr_listed" ]; then
        die "there is no KMBridge${KMB_VERSION:+ $KMB_VERSION} for linux-$KMB_TAG; see https://kmbridge.net/download"
    fi
    _rr_hint=""
    _rr_pm="$(package_manager)"
    [ -n "$_rr_pm" ] && _rr_hint="
       if HTTPS fails on this device, CA certificates may be missing:  $(install_command "$_rr_pm" "$(package_for "$_rr_pm" certs)")"
    die "cannot download the release list; check the network or pass --mirror / --base-url$_rr_hint"
}

version_gt() {
    [ "$1" = "$2" ] && return 1
    _vg_a="$1."
    _vg_b="$2."
    while [ -n "$_vg_a" ] && [ -n "$_vg_b" ]; do
        _vg_x="${_vg_a%%.*}"
        _vg_y="${_vg_b%%.*}"
        [ "$_vg_x" -gt "$_vg_y" ] 2> /dev/null && return 0
        [ "$_vg_x" -lt "$_vg_y" ] 2> /dev/null && return 1
        _vg_a="${_vg_a#*.}"
        _vg_b="${_vg_b#*.}"
    done
    return 1
}

# Run `$1 --version` with a time limit (busybox often has no `timeout`); prints its output.
probe_version() {
    "$1" --version < /dev/null > "$KMB_STAGE/version.out" 2>&1 &
    _pv_pid=$!
    (
        sleep 20 &
        _pv_sleep=$!
        trap 'kill "$_pv_sleep" 2> /dev/null; exit 0' TERM
        wait "$_pv_sleep"
        kill "$_pv_pid" 2> /dev/null
    ) > /dev/null 2>&1 &
    _pv_watch=$!
    wait "$_pv_pid"
    _pv_rc=$?
    kill "$_pv_watch" 2> /dev/null
    wait "$_pv_watch" 2> /dev/null
    cat "$KMB_STAGE/version.out"
    return $_pv_rc
}

installed_version() {
    [ -x "$KMB_PREFIX/bin/kmbridge" ] || return 1
    probe_version "$KMB_PREFIX/bin/kmbridge" | sed -n 's/^Version: //p' | sed -n '1p'
}

# ---------------------------------------------------------------------------
# Staging inside the prefix: same file system as the slot (the final step is a rename), and no RAM
# used for a 6 MB program on devices whose /tmp is memory.
# ---------------------------------------------------------------------------

make_staging() {
    [ -d "$KMB_PREFIX" ] || KMB_NEW_PREFIX=1
    mkdir -p "$KMB_PREFIX" 2> /dev/null || die "cannot create $KMB_PREFIX"
    KMB_STAGE="$KMB_PREFIX/.install.$$"
    rm -rf "$KMB_STAGE"
    (umask 077 && mkdir "$KMB_STAGE") || die "cannot write to $KMB_PREFIX"
}

cleanup_staging() {
    if [ -n "${KMB_STAGE:-}" ] && [ -d "$KMB_STAGE" ]; then
        rm -rf "$KMB_STAGE"
    fi
}

# A first install that stops before install.conf is written takes back the directory it made; after that
# the directory is recorded, and a rerun or --purge finishes or removes it.
on_exit() {
    cleanup_staging
    if [ -n "$KMB_NEW_PREFIX" ] && [ ! -f "$KMB_PREFIX/install.conf" ]; then
        rm -rf "${KMB_PREFIX:?}"
    fi
}

download_and_check() {
    say "downloading KMBridge $KMB_REL_VERSION for linux-$KMB_TAG from $(source_name "$KMB_SOURCE")"
    fetch "$(file_url "$KMB_SOURCE" "$KMB_REL_VERSION" "$KMB_FILE")" "$KMB_STAGE/$KMB_FILE" \
        || die "download of $KMB_FILE failed"
    _dc_sum="$(sha256_of "$KMB_STAGE/$KMB_FILE")"
    [ "$_dc_sum" = "$KMB_SHA" ] || die "checksum of $KMB_FILE does not match SHA256SUMS; the download is damaged, try again"
    _dc_member="${KMB_FILE%.tar.gz}/kmbridge"
    unpack "$KMB_STAGE/$KMB_FILE" "$KMB_STAGE" "$_dc_member" || die "cannot unpack $KMB_FILE (tar and gzip both failed)"
    if ! mv "$KMB_STAGE/$_dc_member" "$KMB_STAGE/kmbridge" || ! chmod 0755 "$KMB_STAGE/kmbridge"; then
        die "cannot prepare the program"
    fi

    _dc_out="$(probe_version "$KMB_STAGE/kmbridge")"
    if ! printf '%s\n' "$_dc_out" | grep -q "^Version: $KMB_REL_VERSION\$"; then
        if [ -n "$KMB_BEST_EFFORT" ]; then
            die "the program does not run on this $(uname -m) device (32-bit ARM other than ARMv5 is best effort)"
        fi
        die "the downloaded program does not run here; its output was: $(printf '%s' "$_dc_out" | sed -n '1,3p')"
    fi
}

# ---------------------------------------------------------------------------
# Service files
# ---------------------------------------------------------------------------

write_file() {
    printf '%s\n' "$2" > "$1.kmb-new" && chmod "$3" "$1.kmb-new" && mv -f "$1.kmb-new" "$1"
}

# Drop the lines ending in the kmbridge marker from a shared startup file (no `sed -i`: not POSIX).
strip_marked_lines() {
    [ -f "$1" ] || return 0
    grep -v "$KMB_MARK\$" "$1" > "$1.kmb-new"
    cat "$1.kmb-new" > "$1"
    rm -f "$1.kmb-new"
}

run_dir() {
    for _rd_dir in /var/run /run /tmp; do
        if can_write "$_rd_dir"; then
            printf '%s/kmbridge\n' "$_rd_dir"
            return 0
        fi
    done
    printf '%s/run\n' "$KMB_PREFIX"
}

# kmbridge-run: start / stop / status for init systems that do not restart a process that exits. The web
# UI's restart and every update end the process normally, so it is started again in a loop. State lives in
# a directory cleared at boot, so a stale PID from before a power cut is never taken for a running bridge.
write_keeper() {
    write_file "$KMB_PREFIX/kmbridge-run" "#!/bin/sh
# Keeps KMBridge running (written by the KMBridge installer).
# Usage: kmbridge-run start|stop|restart|status
PREFIX='$KMB_PREFIX'
RUN='$(run_dir)'
ARGS='--web-port $KMB_WEB_PORT'

# A zombie has an empty cmdline, so it does not count as running.
alive() {
    [ -f \"\$RUN/\$1.pid\" ] || return 1
    pid=\$(cat \"\$RUN/\$1.pid\" 2> /dev/null)
    [ -n \"\$pid\" ] && grep -q kmbridge \"/proc/\$pid/cmdline\" 2> /dev/null
}

case \"\$1\" in
    start)
        alive keeper && exit 0
        alive kmbridge && \"\$PREFIX/kmbridge-run\" stop
        mkdir -p \"\$RUN\" && rm -f \"\$RUN/stop\"
        /bin/sh \"\$PREFIX/kmbridge-run\" loop < /dev/null > /dev/null 2>&1 &
        echo \$! > \"\$RUN/keeper.pid\"
        ;;
    loop)
        trap '' HUP
        cd \"\$PREFIX\" || exit 1
        while [ ! -f \"\$RUN/stop\" ]; do
            ./bin/kmbridge \$ARGS < /dev/null > /dev/null 2>&1 &
            echo \$! > \"\$RUN/kmbridge.pid\"
            wait \$!
            [ -f \"\$RUN/stop\" ] || sleep 3
        done
        ;;
    stop)
        mkdir -p \"\$RUN\" && : > \"\$RUN/stop\"
        alive kmbridge && kill \"\$(cat \"\$RUN/kmbridge.pid\")\" 2> /dev/null
        i=0
        while { alive kmbridge || alive keeper; } && [ \$i -lt 30 ]; do sleep 1; i=\$((i + 1)); done
        alive kmbridge && kill -9 \"\$(cat \"\$RUN/kmbridge.pid\")\" 2> /dev/null
        alive keeper && kill \"\$(cat \"\$RUN/keeper.pid\")\" 2> /dev/null
        rm -f \"\$RUN/keeper.pid\" \"\$RUN/kmbridge.pid\"
        ;;
    restart)
        \"\$PREFIX/kmbridge-run\" stop
        \"\$PREFIX/kmbridge-run\" start
        ;;
    status)
        if alive kmbridge; then echo running; else echo stopped; exit 3; fi
        ;;
    *)
        echo \"usage: \$0 start|stop|restart|status\" >&2
        exit 2
        ;;
esac" 0755 || die "cannot write $KMB_PREFIX/kmbridge-run"
}

service_install() {
    _si_cmd="$KMB_PREFIX/bin/kmbridge --web-port $KMB_WEB_PORT"
    init_supervises "$KMB_INIT" && rm -f "$KMB_PREFIX/kmbridge-run"
    case "$KMB_INIT" in
        systemd)
            write_file /etc/systemd/system/$KMB_SERVICE.service "[Unit]
Description=KMBridge
Wants=network-online.target
After=network-online.target

[Service]
WorkingDirectory=$KMB_PREFIX
ExecStart=$_si_cmd
# The web UI's restart and every update end the process normally; bring it back either way.
Restart=always
RestartSec=3
TimeoutStopSec=30

[Install]
WantedBy=multi-user.target" 0644 || die "cannot write the systemd unit"
            if ! systemctl daemon-reload || ! systemctl enable $KMB_SERVICE > /dev/null 2>&1; then
                die "systemctl enable failed"
            fi
            ;;
        procd)
            # procd has no working-directory setting, and online updates replace bin/kmbridge relative to it.
            write_file /etc/init.d/$KMB_SERVICE "#!/bin/sh /etc/rc.common
# KMBridge (written by the KMBridge installer)
START=99
STOP=10
USE_PROCD=1

start_service() {
    procd_open_instance
    procd_set_param command /bin/sh -c 'cd $KMB_PREFIX && exec ./bin/kmbridge --web-port $KMB_WEB_PORT'
    procd_set_param respawn 3600 3 0
    procd_close_instance
}" 0755 || die "cannot write /etc/init.d/$KMB_SERVICE"
            /etc/init.d/$KMB_SERVICE enable || die "enabling the procd service failed"
            ;;
        openrc)
            write_file /etc/init.d/$KMB_SERVICE "#!/sbin/openrc-run
# KMBridge (written by the KMBridge installer)
name=KMBridge
command='$KMB_PREFIX/bin/kmbridge'
command_args='--web-port $KMB_WEB_PORT'
directory='$KMB_PREFIX'
supervisor=supervise-daemon
respawn_delay=3
respawn_max=0

depend() {
    need net
}" 0755 || die "cannot write /etc/init.d/$KMB_SERVICE"
            rc-update add $KMB_SERVICE default > /dev/null || die "rc-update failed"
            ;;
        supervisor)
            _si_dir="$(supervisor_conf_dir)" || die "no supervisor configuration directory"
            _si_ext=conf
            [ "$_si_dir" = /etc/supervisor/conf.d ] || _si_ext=ini
            write_file "$_si_dir/$KMB_SERVICE.$_si_ext" "; KMBridge (written by the KMBridge installer)
[program:$KMB_SERVICE]
command=$_si_cmd
directory=$KMB_PREFIX
autostart=true
autorestart=true
startsecs=3
stopsignal=TERM
stopwaitsecs=30" 0644 || die "cannot write the supervisor program"
            if ! supervisorctl reread > /dev/null || ! supervisorctl update > /dev/null; then
                die "supervisorctl update failed"
            fi
            ;;
        sysv)
            write_keeper
            write_file /etc/init.d/$KMB_SERVICE "#!/bin/sh
### BEGIN INIT INFO
# Provides:          $KMB_SERVICE
# Required-Start:    \$network \$remote_fs
# Required-Stop:     \$network \$remote_fs
# Default-Start:     2 3 4 5
# Default-Stop:      0 1 6
# Short-Description: KMBridge
### END INIT INFO
exec '$KMB_PREFIX/kmbridge-run' \"\$@\"" 0755 || die "cannot write /etc/init.d/$KMB_SERVICE"
            if has update-rc.d; then
                update-rc.d $KMB_SERVICE defaults > /dev/null 2>&1 || die "update-rc.d failed"
            else
                chkconfig --add $KMB_SERVICE > /dev/null 2>&1 || die "chkconfig failed"
            fi
            ;;
        rcs)
            write_keeper
            write_file /etc/init.d/S99$KMB_SERVICE "#!/bin/sh
# KMBridge (written by the KMBridge installer)
exec '$KMB_PREFIX/kmbridge-run' \"\$@\"" 0755 || die "cannot write /etc/init.d/S99$KMB_SERVICE"
            ;;
        entware)
            write_keeper
            write_file /opt/etc/init.d/S99$KMB_SERVICE "#!/bin/sh
# KMBridge, started by Entware (written by the KMBridge installer)
case \"\$1\" in
    check) exec '$KMB_PREFIX/kmbridge-run' status ;;
    kill) exec '$KMB_PREFIX/kmbridge-run' stop ;;
    *) exec '$KMB_PREFIX/kmbridge-run' \"\$1\" ;;
esac" 0755 || die "cannot write /opt/etc/init.d/S99$KMB_SERVICE"
            ;;
        merlin)
            write_keeper
            # services-start runs before USB disks are mounted; post-mount runs after each mount.
            case "$KMB_PREFIX" in
                /jffs/*) _si_hook=/jffs/scripts/services-start ;;
                *) _si_hook=/jffs/scripts/post-mount ;;
            esac
            append_marked_line "$_si_hook" "[ -x '$KMB_PREFIX/kmbridge-run' ] && '$KMB_PREFIX/kmbridge-run' start"
            if [ "$(nvram get jffs2_scripts 2> /dev/null)" != 1 ]; then
                warn "custom scripts are off: turn on Administration > System > Enable JFFS custom scripts and configs,
       otherwise KMBridge does not start after a reboot"
            fi
            ;;
        rclocal)
            write_keeper
            append_marked_line "$(rc_local_file)" "'$KMB_PREFIX/kmbridge-run' start"
            ;;
        none)
            write_keeper
            ;;
        *) die "unknown init system $KMB_INIT" ;;
    esac
}

# Add a line to a shared startup script, before its final `exit 0` if it has one.
append_marked_line() {
    mkdir -p "$(dirname "$1")"
    [ -f "$1" ] || printf '#!/bin/sh\n' > "$1"
    strip_marked_lines "$1"
    _al_line="$2 $KMB_MARK"
    if grep -q '^[[:space:]]*exit 0' "$1"; then
        awk -v line="$_al_line" '/^[[:space:]]*exit 0/ && !done { print line; done = 1 } { print }' "$1" > "$1.kmb-new"
    else
        { cat "$1"; printf '%s\n' "$_al_line"; } > "$1.kmb-new"
    fi
    cat "$1.kmb-new" > "$1"
    rm -f "$1.kmb-new"
    chmod 0755 "$1"
}

# Whatever ran before was stopped by service_stop.
service_start() {
    case "$1" in
        systemd) systemctl restart $KMB_SERVICE ;;
        procd) /etc/init.d/$KMB_SERVICE start ;;
        openrc) rc-service $KMB_SERVICE restart > /dev/null 2>&1 || rc-service $KMB_SERVICE start ;;
        supervisor) supervisorctl restart $KMB_SERVICE > /dev/null ;;
        *) "$KMB_PREFIX/kmbridge-run" restart ;;
    esac
}

# Stop whatever an earlier run registered (its init system is in install.conf).
service_stop() {
    case "$1" in
        systemd) systemctl stop $KMB_SERVICE 2> /dev/null ;;
        procd) [ -x /etc/init.d/$KMB_SERVICE ] && /etc/init.d/$KMB_SERVICE stop 2> /dev/null ;;
        openrc) rc-service $KMB_SERVICE stop > /dev/null 2>&1 ;;
        supervisor) supervisorctl stop $KMB_SERVICE > /dev/null 2>&1 ;;
        "") ;;
        *) [ -x "$2/kmbridge-run" ] && "$2/kmbridge-run" stop ;;
    esac
    wait_stopped "$2"
    return 0
}

# procd stops asynchronously, and the data must not be touched while the program still writes to it.
wait_stopped() {
    has readlink || return 0
    _ws_phys="$(cd "$1" 2> /dev/null && pwd -P)"
    _ws_i=0
    while [ $_ws_i -lt 30 ]; do
        _ws_busy=""
        for _ws_exe in /proc/[0-9]*/exe; do
            case "$(readlink "$_ws_exe" 2> /dev/null)" in
                "$1"/bin/kmbridge* | "${_ws_phys:-$1}"/bin/kmbridge*)
                    _ws_busy=1
                    break
                    ;;
            esac
        done
        [ -n "$_ws_busy" ] || return 0
        sleep 1
        _ws_i=$((_ws_i + 1))
    done
    warn "KMBridge in $1 is still running after 30 seconds"
}

service_remove() {
    case "$1" in
        systemd)
            systemctl disable $KMB_SERVICE > /dev/null 2>&1
            rm -f /etc/systemd/system/$KMB_SERVICE.service
            systemctl daemon-reload 2> /dev/null
            ;;
        procd)
            [ -x /etc/init.d/$KMB_SERVICE ] && /etc/init.d/$KMB_SERVICE disable 2> /dev/null
            rm -f /etc/init.d/$KMB_SERVICE
            ;;
        openrc)
            rc-update del $KMB_SERVICE default > /dev/null 2>&1
            rm -f /etc/init.d/$KMB_SERVICE
            ;;
        supervisor)
            _sr_dir="$(supervisor_conf_dir)" && rm -f "$_sr_dir/$KMB_SERVICE.conf" "$_sr_dir/$KMB_SERVICE.ini"
            supervisorctl reread > /dev/null 2>&1 && supervisorctl update > /dev/null 2>&1
            ;;
        sysv)
            if has update-rc.d; then
                update-rc.d -f $KMB_SERVICE remove > /dev/null 2>&1
            elif has chkconfig; then
                chkconfig --del $KMB_SERVICE > /dev/null 2>&1
            fi
            rm -f /etc/init.d/$KMB_SERVICE
            ;;
        rcs) rm -f /etc/init.d/S99$KMB_SERVICE ;;
        entware) rm -f /opt/etc/init.d/S99$KMB_SERVICE ;;
        merlin)
            strip_marked_lines /jffs/scripts/services-start
            strip_marked_lines /jffs/scripts/post-mount
            ;;
        rclocal)
            _sr_file="$(rc_local_file)" && strip_marked_lines "$_sr_file"
            ;;
    esac
    return 0
}

read_install_conf() {
    KMB_OLD_INIT=""
    KMB_OLD_WEB_PORT=""
    [ -f "$1/install.conf" ] || return 0
    KMB_OLD_INIT="$(sed -n 's/^init=//p' "$1/install.conf")"
    KMB_OLD_WEB_PORT="$(sed -n 's/^web_port=//p' "$1/install.conf")"
    case "$KMB_OLD_WEB_PORT" in
        "" | *[!0-9]*) KMB_OLD_WEB_PORT="" ;;
    esac
}

# Also left behind by --uninstall (empty values): marks the data as ours for a later install or --purge.
write_install_conf() {
    write_file "$KMB_PREFIX/install.conf" "# Written by the KMBridge installer; read by it on the next run and by --uninstall.
init=$1
web_port=$2
installed=$3" 0644 || die "cannot write $KMB_PREFIX/install.conf"
}

# On a router the default route leaves by the WAN; the web UI is reached from the LAN bridge.
device_address() {
    _da_ip=""
    if has ip; then
        for _da_dev in br-lan br0; do
            _da_ip="$(ip addr show dev "$_da_dev" 2> /dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | sed -n '1p')"
            [ -z "$_da_ip" ] || break
        done
        [ -n "$_da_ip" ] || _da_ip="$(ip route get 1.1.1.1 2> /dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')"
    fi
    if [ -z "$_da_ip" ] && has hostname; then
        # shellcheck disable=SC2046 # first address of the list
        set -- $(hostname -I 2> /dev/null)
        _da_ip="${1:-}"
    fi
    printf '%s\n' "${_da_ip:-<this device>}"
}

wait_for_web() {
    _ww_i=0
    while [ $_ww_i -lt 30 ]; do
        for _ww_tool in $KMB_DOWNLOADERS; do
            case "$_ww_tool" in
                curl) curl -s -o /dev/null --max-time 2 "http://127.0.0.1:$KMB_WEB_PORT/" 2> /dev/null && return 0 ;;
                wget) wget -q -T 2 -O /dev/null "http://127.0.0.1:$KMB_WEB_PORT/" 2> /dev/null && return 0 ;;
                uclient-fetch) uclient-fetch -q -T 2 -O /dev/null "http://127.0.0.1:$KMB_WEB_PORT/" 2> /dev/null && return 0 ;;
                busybox-wget) busybox wget -q -T 2 -O /dev/null "http://127.0.0.1:$KMB_WEB_PORT/" 2> /dev/null && return 0 ;;
            esac
        done
        sleep 1
        _ww_i=$((_ww_i + 1))
    done
    return 1
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

do_install() {
    detect_arch
    check_legacy_layout
    if is_haos && [ -z "$KMB_INIT" ]; then
        die "this is Home Assistant OS, where KMBridge runs as an app rather than on the host; see https://kmbridge.net/download"
    fi
    choose_prefix
    [ -n "$KMB_INIT" ] || KMB_INIT="$(detect_init)"
    _di_target="$(service_target "$KMB_INIT")"
    if [ -n "$KMB_IS_ROOT" ] && [ -n "$_di_target" ] && ! can_write "$_di_target"; then
        die "cannot register the $KMB_INIT service: $_di_target cannot be written; --init none installs without starting at boot"
    fi
    detect_tools
    read_install_conf "$KMB_PREFIX"
    # Running it again to repair must not move the web UI back to 8080.
    [ -n "$KMB_WEB_PORT_SET" ] || [ -z "$KMB_OLD_WEB_PORT" ] || KMB_WEB_PORT="$KMB_OLD_WEB_PORT"

    if [ -n "$KMB_DRY_RUN" ]; then
        say "processor: $(uname -m) -> linux-$KMB_TAG${KMB_BEST_EFFORT:+ (best effort)}"
        say "install into: $KMB_PREFIX (program bin/kmbridge, data configs/)"
        say "service: $KMB_INIT$(init_supervises "$KMB_INIT" || echo ', kept running by kmbridge-run')"
        say "downloaders:${KMB_DOWNLOADERS:- none}; checksum: ${KMB_HASHER:-none}"
        [ -z "$KMB_MISSING" ] || say "missing:$KMB_MISSING"
        say "version: ${KMB_VERSION:-latest}; web port: $KMB_WEB_PORT"
        return 0
    fi

    resolve_missing_tools
    make_staging
    resolve_release

    _di_current="$(installed_version 2> /dev/null)"
    _di_replace=1
    if [ -n "$_di_current" ] && version_gt "$_di_current" "$KMB_REL_VERSION" && [ -z "$KMB_FORCE" ]; then
        say "keeping the installed $_di_current (newer than $KMB_REL_VERSION; --force replaces it)"
        _di_replace=""
        KMB_REL_VERSION="$_di_current"
    elif [ "$_di_current" = "$KMB_REL_VERSION" ] && [ -z "$KMB_FORCE" ]; then
        say "$_di_current is already installed; refreshing the service"
        _di_replace=""
    fi

    [ -z "$_di_replace" ] || download_and_check

    service_stop "$KMB_OLD_INIT" "$KMB_PREFIX"
    if [ -n "$KMB_OLD_INIT" ] && [ "$KMB_OLD_INIT" != "$KMB_INIT" ]; then
        service_remove "$KMB_OLD_INIT"
    fi

    mkdir -p "$KMB_PREFIX/bin" || die "cannot create $KMB_PREFIX/bin"
    # The data holds the license and the device key.
    [ -d "$KMB_PREFIX/configs" ] || (umask 077 && mkdir "$KMB_PREFIX/configs") || die "cannot create $KMB_PREFIX/configs"
    if [ -n "$_di_replace" ]; then
        if [ -f "$KMB_PREFIX/bin/kmbridge" ]; then
            mv -f "$KMB_PREFIX/bin/kmbridge" "$KMB_PREFIX/bin/kmbridge.bak" || die "cannot keep the previous program"
        fi
        mv -f "$KMB_STAGE/kmbridge" "$KMB_PREFIX/bin/kmbridge" || die "cannot move the program into $KMB_PREFIX/bin"
        # Both describe the program that was in the slot: the trial of a web update, and the container image it
        # was installed over (this layout has none).
        rm -f "$KMB_PREFIX/bin/kmbridge.trial" "$KMB_PREFIX/bin/kmbridge.base"
    fi
    cleanup_staging

    write_install_conf "$KMB_INIT" "$KMB_WEB_PORT" "$KMB_REL_VERSION"
    service_install

    if [ -n "$KMB_NO_START" ]; then
        say "installed KMBridge $KMB_REL_VERSION in $KMB_PREFIX (not started)"
    else
        service_start "$KMB_INIT" || die "starting the service failed"
        if wait_for_web; then
            say "KMBridge $KMB_REL_VERSION is running: open http://$(device_address):$KMB_WEB_PORT and create the admin account"
        else
            warn "KMBridge $KMB_REL_VERSION is installed, but the web UI did not answer on port $KMB_WEB_PORT within 30 seconds"
        fi
    fi
    if [ "$KMB_INIT" = none ]; then
        if can_write /etc; then
            warn "nothing starts KMBridge at boot; add this line to the device's startup script:
       '$KMB_PREFIX/kmbridge-run' start"
        else
            warn "nothing starts KMBridge at boot: this system's startup files are read-only; after a restart, start it with
       '$KMB_PREFIX/kmbridge-run' start"
        fi
    fi
}

do_uninstall() {
    if [ -z "$KMB_PREFIX" ]; then
        KMB_PREFIX="$(find_installed_prefix)" || die "no KMBridge installed by this script was found (pass --prefix)"
    fi
    # Only a directory this script made is ever deleted.
    [ -f "$KMB_PREFIX/install.conf" ] || die "$KMB_PREFIX was not installed by this script"
    read_install_conf "$KMB_PREFIX"
    if [ -n "$KMB_DRY_RUN" ]; then
        say "would stop and remove the ${KMB_OLD_INIT:-(already removed)} service and the program in $KMB_PREFIX"
        [ -z "$KMB_PURGE" ] || say "would delete $KMB_PREFIX with its data"
        return 0
    fi
    service_stop "$KMB_OLD_INIT" "$KMB_PREFIX"
    service_remove "$KMB_OLD_INIT"
    _du_run="$(sed -n "s/^RUN='\(.*\)'\$/\1/p" "$KMB_PREFIX/kmbridge-run" 2> /dev/null)"
    case "$_du_run" in
        */kmbridge) rm -rf "$_du_run" ;;
    esac
    if [ -n "$KMB_PURGE" ]; then
        rm -rf "${KMB_PREFIX:?}"
        say "removed KMBridge and its data from $KMB_PREFIX"
    else
        rm -rf "${KMB_PREFIX:?}/bin" "${KMB_PREFIX:?}/kmbridge-run" "${KMB_PREFIX:?}/run"
        write_install_conf "" "" ""
        say "removed KMBridge; the data stays in $KMB_PREFIX/configs (--purge deletes it)"
    fi
}

main() {
    KMB_PREFIX=""
    KMB_VERSION=""
    KMB_WEB_PORT=8080
    KMB_WEB_PORT_SET=""
    KMB_INIT=""
    KMB_MIRROR=auto
    KMB_BASE_URL=""
    KMB_INSTALL_DEPS=""
    KMB_FORCE=""
    KMB_NO_START=""
    KMB_DRY_RUN=""
    KMB_PURGE=""
    KMB_ACTION=install
    KMB_STAGE=""
    KMB_NEW_PREFIX=""

    while [ $# -gt 0 ]; do
        case "$1" in
            --prefix) KMB_PREFIX="${2:-}"; shift ;;
            --version) KMB_VERSION="${2:-}"; shift ;;
            --web-port) KMB_WEB_PORT="${2:-}" KMB_WEB_PORT_SET=1; shift ;;
            --init) KMB_INIT="${2:-}"; shift ;;
            --mirror) KMB_MIRROR="${2:-}"; shift ;;
            --base-url) KMB_BASE_URL="${2:-}"; shift ;;
            --prefix=*) KMB_PREFIX="${1#*=}" ;;
            --version=*) KMB_VERSION="${1#*=}" ;;
            --web-port=*) KMB_WEB_PORT="${1#*=}" KMB_WEB_PORT_SET=1 ;;
            --init=*) KMB_INIT="${1#*=}" ;;
            --mirror=*) KMB_MIRROR="${1#*=}" ;;
            --base-url=*) KMB_BASE_URL="${1#*=}" ;;
            --install-deps) KMB_INSTALL_DEPS=1 ;;
            --force) KMB_FORCE=1 ;;
            --no-start) KMB_NO_START=1 ;;
            --dry-run) KMB_DRY_RUN=1 ;;
            --uninstall) KMB_ACTION=uninstall ;;
            --purge) KMB_ACTION=uninstall KMB_PURGE=1 ;;
            -h | --help) usage; exit 0 ;;
            *) usage >&2; die "unknown option $1" ;;
        esac
        shift
    done

    case "$KMB_PREFIX" in
        *[!A-Za-z0-9/._-]*) die "--prefix may contain only letters, digits and / . _ -" ;;
        "" | /?*) KMB_PREFIX="${KMB_PREFIX%/}" ;;
        *) die "--prefix must be an absolute path below /" ;;
    esac
    case "$KMB_VERSION" in
        "" | [0-9]*.[0-9]*.[0-9]*) ;;
        *) die "--version takes x.y.z" ;;
    esac
    case "$KMB_WEB_PORT" in
        "" | *[!0-9]*) die "--web-port takes a number" ;;
    esac
    [ "$KMB_WEB_PORT" -ge 1 ] && [ "$KMB_WEB_PORT" -le 65535 ] || die "--web-port takes 1-65535"
    case "$KMB_INIT" in
        "" | systemd | procd | openrc | supervisor | sysv | rcs | entware | merlin | rclocal | none) ;;
        *) die "unknown --init $KMB_INIT" ;;
    esac

    umask 022
    init_has
    extend_path
    KMB_IS_ROOT=""
    [ "$(current_uid)" != 0 ] || KMB_IS_ROOT=1
    [ -n "$KMB_DRY_RUN" ] || [ -n "$KMB_IS_ROOT" ] || die "run as root (for example: curl -fsSL https://kmbridge.net/install.sh | sudo sh)"
    trap on_exit EXIT
    trap 'on_exit; exit 130' INT TERM

    if [ "$KMB_ACTION" = uninstall ]; then
        do_uninstall
    else
        do_install
    fi
}

main "$@"
