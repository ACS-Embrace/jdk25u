#!/bin/bash
# JDK 25.0.5.1 static libraries for iOS arm64 (device), as built on the Mac for the Embrace GraalVM 25
# iOS experiment. Experiment only. First built for 25.0.5.0.3 on 17 Nov 2026; this version, for
# GraalVM 25.6.5.1, on 2 Dec 2026.
#
# Toolchain: macOS 26 (Darwin 25.6), Xcode 27.2 (27B52), Apple clang 21.0.0, iPhoneOS 27.2 SDK,
#            GNU Make 3.81 (system), GNU Autoconf (Homebrew), boot and build JDK Temurin 25.0.5+8.
# Source: this branch (jdk25u tag jdk-25.0.5.1-ga plus the commits on top), for GraalVM 25.6.5.1.
# Run with BOOT, CUPS, GRAALVM, SVM_CLIBS and GLUON_VMONE set (see each below).
#
# iOS notes:
#   - The minimal JVM variant and --disable-fallback-linker: the default zero variant and the fallback
#     linker need libffi, which the iPhoneOS SDK lacks. The app is built with -H:-ForeignAPISupport.
#   - iOS has no cups headers; the cups/ folder from the macOS SDK (usr/include/cups) is used.

set -e
SRC=${SRC:-$PWD}                                         # this repository
BOOT=${BOOT:?set BOOT to a JDK 25 for macOS aarch64}     # a plain OpenJDK 25, here Temurin 25.0.5+8
CUPS=${CUPS:?set CUPS to a folder holding cups/ headers}
SDK=$(xcrun --sdk iphoneos --show-sdk-path)

cd "$SRC"
bash configure --with-conf-name=ios-aarch64 --enable-headless-only \
    --with-boot-jdk="$BOOT" --with-build-jdk="$BOOT" \
    --openjdk-target=aarch64-macos-ios \
    --with-cups-include="$CUPS" --with-sysroot="$SDK" \
    --with-jvm-variants=minimal --disable-fallback-linker \
    --with-version-opt=embrace-experiment --disable-warnings-as-errors
make CONF=ios-aarch64 JOBS=4 static-libs
# Result: 24 static libraries under build/ios-aarch64/support/native/**.a, all objects platform iOS.

# ---- Post-build: the folder Substrate is given with -Djavalibspath. It holds:
#   libvmone.a, which Substrate links: every JDK object plus GraalVM's C support objects;
#   for GraalVM 25.6 and later, each JDK JNI library as its own lib<name>.a with a lib<name>.a.symbols
#   manifest, and libjvm.a with its manifest, which native-image checks and reads (Substrate passes the
#   folder as -H:CLibraryPath when libjava.a.symbols is there).
# GRAALVM points at the GraalVM 25.6 home for macOS aarch64 (Contents/Home): its darwin-aarch64
# manifests give each library's dependencies and JNI symbols, kept where our iOS archive defines the symbol.
GRAALVM=${GRAALVM:?set GRAALVM to the GraalVM 25.6 home}
# SVM_CLIBS: GraalVM's own C support objects (libchelper, the JVM shim, the darwin Foundation helper),
# compiled for iOS arm64 from oracle/graal tag vm-25.6.5.1, in libchelper/, jvm/ and darwin/ (16 objects).
SVM_CLIBS=${SVM_CLIBS:?set SVM_CLIBS to the compiled GraalVM C support objects}
# GLUON_VMONE: lib/libvmone.a from Gluon's javaStaticSdk 24-2.1 for ios-arm64, for 4 objects kept from it.
GLUON_VMONE=${GLUON_VMONE:?set GLUON_VMONE to the Gluon 24-2.1 ios-arm64 libvmone.a}
W=${W:-$SRC/build/vmone}; OUT=$W/ios-arm64/lib
NATIVE=$SRC/build/ios-aarch64/support/native
AR="xcrun ar"; NM="xcrun nm"
rm -rf "$W/obj" "$W/ios-arm64"; mkdir -p "$W/obj/jdk" "$W/obj/svm" "$W/obj/gluon" "$OUT"
# 1. every object from every JDK static library, one folder per library so equal names do not collide
for a in $(find "$NATIVE" -name '*.a' | sort); do
    d="$W/obj/jdk/$(basename "$a" .a)"; mkdir -p "$d"; ( cd "$d" && $AR x "$a" )
done
# 2. GraalVM's C support objects. GraalVM 25.6's JVM shim defines JVM_GetManagement.
cp "$SVM_CLIBS"/libchelper/*.o "$SVM_CLIBS"/jvm/*.o "$SVM_CLIBS"/darwin/*.o "$W/obj/svm/"
# 3. four objects kept from Gluon's libvmone.a
#    (splashscreen_stubs.o is not needed: the JDK's libjli.a defines the DoSplash* functions itself)
( cd "$W/obj/gluon" && $AR x "$GLUON_VMONE" AccessController.o SecurityManager.o dummy.o debug.o )
$AR rcs "$OUT/libvmone.a" $(find "$W/obj" -name '*.o' | sort)
xcrun ranlib "$OUT/libvmone.a"
# 4. per-library archives and manifests for GraalVM 25.6. Mach-O symbol names carry a leading
#    underscore; the manifests do not.
manifest() { # $1 archive, $2 GraalVM's darwin-aarch64 manifest (may be missing), $3 output
    local defined; defined=$($NM -g -U "$1" 2>/dev/null | awk 'NF==3{print $3}' | sed 's/^_//' | sort -u)
    { # a library may have no dependencies or no JNI symbols, so an empty grep is not a failure
        if [ -f "$2" ]; then
            grep '^dependency:' "$2" || true
            grep -v '^dependency:' "$2" | grep -v '^$' | grep -Fxf <(echo "$defined") || true
        else echo "$defined" | grep -E '^(Java_|JNI_On|JVM_)' || true; fi
    } > "$3"
}
HOST=$GRAALVM/lib/static/darwin-aarch64
for a in $(find "$NATIVE" -path '*/static/*.a' | sort); do
    n=$(basename "$a"); cp "$a" "$OUT/$n"; manifest "$a" "$HOST/$n.symbols" "$OUT/$n.symbols"
done
$AR rcs "$OUT/libjvm.a" "$SVM_CLIBS"/jvm/*.o
xcrun ranlib "$OUT/libjvm.a"
manifest "$OUT/libjvm.a" "$GRAALVM/lib/svm/clibraries/darwin-aarch64/libjvm.a.symbols" "$OUT/libjvm.a.symbols"
for d in $(grep -h '^dependency:' "$OUT"/*.symbols | sort -u | cut -d: -f2); do
    [ -f "$OUT/lib$d.a" ] || { echo "missing archive for dependency $d" >&2; exit 1; }
done
cp "$SRC/LICENSE" "$W/ios-arm64/LICENSE"
( cd "$W/ios-arm64" && rm -f ../vmone-ios-arm64.zip && zip -q -r -X ../vmone-ios-arm64.zip lib LICENSE )
# Result: $W/vmone-ios-arm64.zip, with lib/ and LICENSE at the top level.
