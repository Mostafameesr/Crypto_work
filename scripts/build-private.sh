#!/usr/bin/env bash
set -euo pipefail
umask 077
src=$1
dist=$2
runner_temp=${RUNNER_TEMP:?}
[[ "$SOURCE_SHA" =~ ^[a-f0-9]{40}$ ]] || exit 1
mkdir -m 700 -- "$dist"
work=$(mktemp -d "$runner_temp/crypto-build.XXXXXX")
trap 'rm -rf -- "$work" "$src"' EXIT
export ANDROID_HOME="$work/android-sdk" ANDROID_SDK_ROOT="$work/android-sdk"
export RUSTUP_TOOLCHAIN=1.100.1
cd "$src"

# Never pass GitHub workflow control files, checkout credentials, or delivery secrets
# to private build processes. Only public stage labels and test counts reach Actions.
private_stage() {
    local label=$1
    shift
    echo "Running: $label"
    if ! env -i PATH="$PATH" HOME="$HOME" USER="$USER" JAVA_HOME="$JAVA_HOME" \
        RUNNER_TEMP="$runner_temp" ANDROID_HOME="$ANDROID_HOME" ANDROID_SDK_ROOT="$ANDROID_SDK_ROOT" \
        RUSTUP_TOOLCHAIN="$RUSTUP_TOOLCHAIN" CI=true \
        "$@" >"$work/$label.log" 2>&1; then
        echo "::error::Private build stage failed: $label. Raw diagnostics were not exposed in this public run."
        exit 1
    fi
}
private_stage rust-toolchain env -u RUSTUP_TOOLCHAIN rustup toolchain install 1.100.1 \
    --profile minimal --component rustfmt --target aarch64-linux-android --target x86_64-linux-android
private_stage android-sdk bash scripts/provision-android-sdk.sh "$ANDROID_HOME"
private_stage apk-preflight python3 scripts/test-crypto-pilot.py
private_stage protocol bash -euo pipefail -c '
  cargo fmt --manifest-path native/Cargo.toml --check
  cargo test --manifest-path controlled/core/Cargo.toml --release --locked
  cargo build --manifest-path controlled/core/Cargo.toml --release --locked --example relay_fixture
  cd controlled/relay
  npm ci --ignore-scripts
  node integration.mjs
'
private_stage rust-engine bash scripts/build-android-engine.sh
private_stage inference-engine bash scripts/build-android-ai.sh
private_stage gradle gradle --no-daemon -p android \
    :app:lintDebug :app:testDebugUnitTest :app:assembleDebug :app:assembleDebugAndroidTest \
    :receiver:lintDebug :receiver:testDebugUnitTest :receiver:assembleDebug :receiver:assembleDebugAndroidTest

owner=android/app/build/outputs/apk/debug/app-debug.apk
receiver=android/receiver/build/outputs/apk/debug/receiver-debug.apk
owner_test=android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
receiver_test=android/receiver/build/outputs/apk/androidTest/debug/receiver-debug-androidTest.apk
bt="$ANDROID_HOME/build-tools/37.0.0"
private_stage package-check bash -euo pipefail -c '
    bt=$1
    shift
    test "$("$bt/aapt2" dump packagename "$1")" = com.mostafameesr.crypto
    test "$("$bt/aapt2" dump packagename "$2")" = com.mostafameesr.crypto.receiver
    test "$("$bt/aapt2" dump packagename "$3")" = com.mostafameesr.crypto.test
    test "$("$bt/aapt2" dump packagename "$4")" = com.mostafameesr.crypto.receiver.test
    for apk in "$@"; do
        "$bt/apksigner" verify "$apk"
        "$bt/zipalign" -c -P 16 4 "$apk"
    done
    python3 - "$1" "$2" <<'"'"'PY'"'"'
from sys import argv
from zipfile import ZipFile
with ZipFile(argv[1]) as owner, ZipFile(argv[2]) as receiver:
    native = {p for p in receiver.namelist() if p.startswith("lib/") and p.endswith(".so")}
    assert native == {f"lib/{abi}/libcrypto_native.so" for abi in ("arm64-v8a","x86_64")}
    assert all(f"lib/{abi}/lib{engine}.so" in owner.namelist() for abi in ("arm64-v8a","x86_64") for engine in ("crypto_native","crypto_chat"))
    assert {"assets/LICENSE","assets/NOTICE.md","assets/THIRD-PARTY-NOTICES.txt"} <= set(receiver.namelist())
PY
' _ "$bt" "$owner" "$receiver" "$owner_test" "$receiver_test"

rm -rf -- "$ANDROID_HOME/ndk/28.2.13676358" android/.chat-build native/target controlled/core/target
private_stage emulator-accelerator bash -ec 'test -c /dev/kvm; sudo chmod a+rw /dev/kvm'
private_stage owner-emulator bash scripts/android-launch-smoke.sh "$owner" android17 \
    com.mostafameesr.crypto .MainActivity "$owner_test" \
    com.mostafameesr.crypto.test/androidx.test.runner.AndroidJUnitRunner
private_stage receiver-emulator env CRYPTO_TEST_LOCAL_RELAY=1 bash scripts/android-launch-smoke.sh "$receiver" android17 \
    com.mostafameesr.crypto.receiver com.mostafameesr.crypto.ReceiverActivity "$receiver_test" \
    com.mostafameesr.crypto.receiver.test/androidx.test.runner.AndroidJUnitRunner

install -m 600 "$owner" "$dist/Crypto-Owner-debug.apk"
install -m 600 "$receiver" "$dist/Crypto-Receiver-debug.apk"
install -m 600 "$owner_test" "$dist/Crypto-Owner-tests.apk"
install -m 600 "$receiver_test" "$dist/Crypto-Receiver-tests.apk"
{
    printf 'Source commit: %s\nChannel: DEBUG preview only; never use to replace the owner-signed installation.\n' "$SOURCE_SHA"
    printf 'PASS: local protocol and Worker fixture; lint; debug unit tests; APK IDs, signatures, and alignment.\n'
    printf 'PASS: Android 17 emulator, including connected Receiver against isolated D1.\n'
    for role in owner receiver; do
        count=$(grep -Eo 'OK \([0-9]+ tests?\)' "$work/$role-emulator.log" | tail -n1)
        printf '%s: %s\n' "$role" "$count"
    done
} >"$dist/TEST-RESULTS.txt"
(cd "$dist" && sha256sum ./*.apk TEST-RESULTS.txt > SHA256SUMS && sha256sum --check --status SHA256SUMS)
echo "Private build and all verification stages passed."
