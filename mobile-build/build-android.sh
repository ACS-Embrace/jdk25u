#!/bin/bash
# JDK 25.0.5 static libraries for Android arm64, as built in WSL (Ubuntu) for the Embrace GraalVM 25
# Android experiment. Experiment only. Condensed from the scripts used on 17 to 19 Nov 2026.
#
# Toolchain: Android NDK 28.2.13676358 (clang), API level 28, boot and build JDK Temurin 25 (Linux x64),
#            GNU Make and Autoconf from Ubuntu.
# Source: this branch (jdk25u tag jdk-25.0.5.1-ga plus the commits on top), for GraalVM 25.6.5.1.
# Run with SRC, NDK, BOOT, HDR, SVM_CLIBS, GLUON_VMONE and GRAALVM set (see each below).

set -e
SRC=${SRC:-$PWD}                      # this repository
NDK=${NDK:?set NDK to the Android NDK folder}
TC=$NDK/toolchains/llvm/prebuilt/linux-x86_64
BOOT=${BOOT:?set BOOT to a JDK 25 for Linux x64}   # a plain OpenJDK 25; GraalVM as boot JDK prints CDS
                                                   # messages that end up in generated sources
HDR=${HDR:?set HDR to a folder holding usr/include with cups, fontconfig, alsa and freetype headers}
API=28    # posix_spawn, nl_langinfo and iconv need API 28

cd "$SRC"
bash configure \
    --with-cups-include="$HDR/usr/include" \
    --with-fontconfig-include="$HDR/usr/include" \
    --with-alsa-include="$HDR/usr/include" \
    --with-alsa-lib="$HDR/usr/lib/x86_64-linux-gnu" \
    --with-conf-name=android-linux-aarch64 \
    --enable-headless-only \
    --with-boot-jdk="$BOOT" --with-build-jdk="$BOOT" \
    --with-toolchain-path="$TC/bin" --with-sysroot="$TC/sysroot" --with-toolchain-type=clang \
    --with-jvm-variants=minimal \
    --build=x86_64-unknown-linux-gnu --host=aarch64-linux-android --target=aarch64-linux-android \
    --with-version-opt=embrace-experiment \
    --with-extra-cflags="--target=aarch64-linux-android$API" \
    --with-extra-cxxflags="--target=aarch64-linux-android$API" \
    --with-extra-ldflags="--target=aarch64-linux-android$API" \
    --disable-warnings-as-errors
make CONF=android-linux-aarch64 static-libs
# Result: 24 static libraries under build/android-linux-aarch64/support/native/**.a

# ---- Post-build: the folder Substrate is given with -Djavalibspath. It holds:
#   libvmone.a, which Substrate links: every JDK object plus GraalVM's C support objects;
#   for GraalVM 25.6 and later, each JDK JNI library as its own lib<name>.a with a lib<name>.a.symbols
#   manifest, and libjvm.a with its manifest, which native-image checks and reads (Substrate passes the
#   folder as -H:CLibraryPath when libjava.a.symbols is there).
# GRAALVM points at the GraalVM 25.6 home: its linux-amd64 manifests give each library's dependencies
# and JNI symbols, kept where our Android archive defines the symbol.
GRAALVM=${GRAALVM:?set GRAALVM to the GraalVM 25.6 home}
W=${W:-$SRC/build/vmone}; OUT=$W/android-aarch64/lib
AR=$TC/bin/llvm-ar; NM=$TC/bin/llvm-nm
NATIVE=$SRC/build/android-linux-aarch64/support/native
rm -rf "$W/obj" "$OUT"; mkdir -p "$W/obj/jdk" "$W/obj/svm" "$W/obj/gluon" "$OUT"
# 1. every object from every JDK static library, one folder per library so equal names do not collide
for a in $(find "$NATIVE" -name '*.a' | sort); do
    d="$W/obj/jdk/$(basename "$a" .a)"; mkdir -p "$d"; ( cd "$d" && "$AR" x "$a" )
done
# 2. GraalVM's own C support objects (libchelper, the JVM shim, libcontainer), compiled for Android
#    arm64 from oracle/graal tag vm-25.6.5.1 (SVM_CLIBS points at the compiled objects). GraalVM 25.6's
#    JVM shim defines JVM_GetManagement, so the fallback the 25.5 build needed is gone.
cp "$SVM_CLIBS"/libchelper/*.o "$SVM_CLIBS"/jvm/*.o "$SVM_CLIBS"/libcontainer/*.o "$W/obj/svm/"
# 3. four objects kept from Gluon's javaStaticSdk 24-2.1 android-aarch64 libvmone.a
( cd "$W/obj/gluon" && "$AR" x "$GLUON_VMONE" AccessController.o SecurityManager.o dummy.o debug.o )
"$AR" rcs "$OUT/libvmone.a" $(find "$W/obj" -name '*.o' | sort)
# 4. per-library archives and manifests for GraalVM 25.6
manifest() { # $1 archive, $2 GraalVM's linux-amd64 manifest (may be missing), $3 output
    local defined; defined=$("$NM" --defined-only -g "$1" 2>/dev/null | awk 'NF==3{print $3}' | sort -u)
    { # a library may have no dependencies or no JNI symbols, so an empty grep is not a failure
        if [ -f "$2" ]; then
            grep '^dependency:' "$2" || true
            grep -v '^dependency:' "$2" | grep -v '^$' | grep -Fxf <(echo "$defined") || true
        else echo "$defined" | grep -E '^(Java_|JNI_On|JVM_)' || true; fi
    } > "$3"
}
HOST=$GRAALVM/lib/static/linux-amd64/glibc
for a in $(find "$NATIVE" -path '*/static/*.a' | sort); do
    n=$(basename "$a"); cp "$a" "$OUT/$n"; manifest "$a" "$HOST/$n.symbols" "$OUT/$n.symbols"
done
"$AR" rcs "$OUT/libjvm.a" "$SVM_CLIBS"/jvm/*.o
manifest "$OUT/libjvm.a" "$GRAALVM/lib/svm/clibraries/linux-amd64/glibc/libjvm.a.symbols" "$OUT/libjvm.a.symbols"
for d in $(grep -h '^dependency:' "$OUT"/*.symbols | sort -u | cut -d: -f2); do
    [ -f "$OUT/lib$d.a" ] || { echo "missing archive for dependency $d" >&2; exit 1; }
done
