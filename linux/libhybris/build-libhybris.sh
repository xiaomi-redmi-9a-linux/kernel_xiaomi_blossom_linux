#!/bin/sh
# Build the patched libhybris fork for Alpine aarch64/musl on the Redmi 9A.
#
# This script intentionally uses the in-workspace patched fork instead of
# cloning upstream master and trying to re-apply removed patches.
#
# Common usage:
#   On the phone:  ./build-libhybris.sh
#   Cross build:   DESTDIR=/tmp/hybris-root STAGE_DIR=... ./build-libhybris.sh
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKSPACE_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"

LIBHYBRIS_SRC="${LIBHYBRIS_SRC:-$WORKSPACE_DIR/libhybris}"
ANDROID_HEADERS="${ANDROID_HEADERS:-/root/android-headers}"
BUILD_ROOT="${BUILD_ROOT:-/tmp/libhybris-build-$$}"
PREFIX="${PREFIX:-/usr}"
STAGE_DIR="${STAGE_DIR:-${LIBHYBRIS_STAGE_DIR:-}}"
DEFAULT_LD_PATH="${HYBRIS_LD_LIBRARY_PATH:-/vendor/lib64/egl:/vendor/lib64/hw:/vendor/lib64:/system/lib64:/apex/com.android.runtime/lib64/bionic}"

if [ ! -d "$LIBHYBRIS_SRC/hybris" ]; then
	echo "Error: patched libhybris source not found at $LIBHYBRIS_SRC" >&2
	echo "       Set LIBHYBRIS_SRC to the workspace libhybris fork." >&2
	exit 1
fi

if [ ! -d "$ANDROID_HEADERS" ]; then
	echo "Error: Android headers directory not found: $ANDROID_HEADERS" >&2
	echo "       Set ANDROID_HEADERS to the API 30+ extracted headers." >&2
	exit 1
fi

echo "======================================================================"
echo " libhybris build (aarch64/musl, PowerVR fbdev)"
echo " Source : $LIBHYBRIS_SRC"
echo " Headers: $ANDROID_HEADERS"
echo " Prefix : $PREFIX"
echo "======================================================================"

# 1. Install build dependencies when running on Alpine.
if [ "${SKIP_APK:-0}" != "1" ] && command -v apk >/dev/null 2>&1; then
	apk add --no-cache build-base autoconf automake libtool pkgconf linux-headers vulkan-headers
fi

# 2. Copy the patched fork into a clean build tree.
rm -rf "$BUILD_ROOT"
mkdir -p "$BUILD_ROOT"
# The autotools project lives in the hybris/ subdirectory of the fork.
cp -a "$LIBHYBRIS_SRC/hybris/." "$BUILD_ROOT/"
rm -rf "$BUILD_ROOT/.git"
cd "$BUILD_ROOT"

# 3. Generate and configure. fbdev is compiled in unconditionally in this
# fork; --enable-fbdev and --enable-android-version are not valid options.
# The fork's configure.ac omits AC_CANONICAL_HOST, so --host would otherwise be
# ignored and configure would try to execute aarch64 test binaries on the host.
if ! grep -q AC_CANONICAL_HOST configure.ac; then
	sed -i '/AC_CONFIG_SRCDIR/a AC_CANONICAL_HOST' configure.ac
fi
# This fork's autogen.sh runs configure itself unless NOCONFIGURE is set.  Use
# the explicit invocation below so cross-compilation flags are not skipped.
# Do not pass --enable-wayland=no: the fork checks Wayland dependencies
# whenever the option is present and exits when they are missing.
NOCONFIGURE=1 ./autogen.sh
CONFIGURE_EXTRA_ARGS="${LIBHYBRIS_CONFIGURE_ARGS:-}"

# shellcheck disable=SC2086
./configure \
	--build="${LIBHYBRIS_BUILD_TRIPLE:-x86_64-pc-linux-gnu}" \
	--host="${LIBHYBRIS_HOST_TRIPLE:-aarch64-alpine-linux-musl}" \
	--prefix="$PREFIX" \
	--sysconfdir=/etc \
	--enable-arch="${LIBHYBRIS_ARCH:-arm64}" \
	--enable-mali-quirks=no \
	--enable-adreno-quirks=no \
	--with-default-egl-platform=fbdev \
	--with-default-hybris-ld-library-path="$DEFAULT_LD_PATH" \
	--with-android-headers="$ANDROID_HEADERS" \
	$CONFIGURE_EXTRA_ARGS \
	CFLAGS="-O2 -fPIC -D__MUSL__ -D_GNU_SOURCE -I$ANDROID_HEADERS" \
	CXXFLAGS="-O2 -fPIC -D__MUSL__ -D_GNU_SOURCE -I$ANDROID_HEADERS"

# 4. Build and install.
JOBS="${JOBS:-1}"
if [ -z "${JOBS_OVERRIDE:-}" ] && command -v nproc >/dev/null 2>&1; then
	JOBS="$(nproc)"
fi
make -j"$JOBS"
if [ -n "${DESTDIR:-}" ]; then
	make install DESTDIR="$DESTDIR"
else
	make install
fi

# 5. Optional local artifact staging for the rootfs image builder.
if [ -n "$STAGE_DIR" ]; then
	install_root="${DESTDIR:-}"
	stage_lib="$install_root$PREFIX/lib"
	stage_dest="$STAGE_DIR$PREFIX/lib"
	mkdir -p "$stage_dest"
	# Cross builds set DESTDIR=STAGE_DIR, so make install has already placed
	# the artifacts where this helper would copy them.
	if [ "$stage_lib" != "$stage_dest" ]; then
		for pattern in \
			"$stage_lib"/libEGL.so* \
			"$stage_lib"/libGLESv2.so* \
			"$stage_lib"/libGLESv1_CM.so* \
			"$stage_lib"/libhybris-common.so* \
			"$stage_lib"/libvulkan.so*; do
			for f in $pattern; do
				[ -e "$f" ] || continue
				cp -a "$f" "$stage_dest/"
			done
		done
		if [ -d "$stage_lib/libhybris" ]; then
			cp -a "$stage_lib/libhybris" "$stage_dest/"
		fi
	fi
	echo "Staged libhybris artifacts in $STAGE_DIR"
fi

echo "[✔] Patched libhybris built and installed successfully!"
