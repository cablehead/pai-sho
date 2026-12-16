#!/bin/sh
# Builds libpai_sho.a for 64-bit ARM Android, then links it with the JNI
# names in app/src/main/c/jni.c into app/src/main/jniLibs/arm64-v8a/libpaisho.so,
# which Gradle packs into the APK. Run it before `gradle assembleRelease`.
#
# ANDROID_NDK_HOME is the NDK's folder.
set -eu

: "${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME to the Android NDK folder}"
here=$(cd "$(dirname "$0")" && pwd)
api=29
target=aarch64-linux-android
bin="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/darwin-x86_64/bin"
[ -d "$bin" ] || bin="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
cc="$bin/$target$api-clang"

export CC_aarch64_linux_android="$cc"
export AR_aarch64_linux_android="$bin/llvm-ar"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$cc"

cd "$here/.."
cargo build --lib --release --target "$target"
lib="${CARGO_TARGET_DIR:-target}/$target/release/libpai_sho.a"

out="$here/app/src/main/jniLibs/arm64-v8a"
mkdir -p "$out"
"$cc" -shared -fPIC -o "$out/libpaisho.so" \
    -I "$here/../include" "$here/app/src/main/c/jni.c" \
    "$lib" \
    -llog -ldl -lm -s
ls -l "$out/libpaisho.so"
