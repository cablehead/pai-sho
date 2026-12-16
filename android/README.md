# pai-sho for Android

The Android app runs pai-sho inside itself, as the iOS app does, so an Android
device with no pai-sho daemon of its own can reach a peer's ports. It takes up
an invitation, lists each peer with the ports it shares, and opens a port's
page full screen in a web view. The page opens over http first, and once more
over https when http fails.

It builds for 64-bit ARM only.

## Building

You need JDK 17, the Android SDK with platform 35, the Android NDK, and Rust's
`aarch64-linux-android` target.

```sh
rustup target add aarch64-linux-android
ANDROID_NDK_HOME=<the NDK folder> ./build-rust.sh
echo "sdk.dir=<the SDK folder>" > local.properties
./gradlew assembleRelease
```

`build-rust.sh` builds `libpai_sho.a` and links it with the JNI names in
`app/src/main/c/jni.c` into `libpaisho.so`, which Gradle packs into the APK.
The APK is `app/build/outputs/apk/release/app-release.apk`. It is signed with
the debug key, so it installs by hand, not from a store.
