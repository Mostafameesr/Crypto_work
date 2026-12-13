#!/usr/bin/env bash
set -euo pipefail
umask 077
src=$1
dist=$2
runner_temp=${RUNNER_TEMP:?}
IFS= read -r SOURCE_SHA < "$3"
started_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)
[[ "$SOURCE_SHA" =~ ^[a-f0-9]{40}$ ]] || exit 1
mkdir -m 700 -- "$dist"
work=$(mktemp -d "$runner_temp/crypto-build.XXXXXX")
cleanup() {
    local status=$?
    trap - EXIT
    rm -rf -- "$work" "$src" >/dev/null 2>&1 || true
    rm -f -- "$1" >/dev/null 2>&1 || true
    exit "$status"
}
trap 'cleanup "$3"' EXIT
export ANDROID_HOME="$work/android-sdk" ANDROID_SDK_ROOT="$work/android-sdk"
export RUSTUP_TOOLCHAIN=1.100.1
export GRADLE_USER_HOME="$work/gradle-home"
mkdir -m 700 -- "$GRADLE_USER_HOME"
printf '%s\n' 'systemProp.org.gradle.internal.http.connectionTimeout=60000' \
    'systemProp.org.gradle.internal.http.socketTimeout=120000' 'org.gradle.workers.max=3' > "$GRADLE_USER_HOME/gradle.properties"
cd "$src"

# Never pass GitHub workflow control files, checkout credentials, or delivery secrets
# to private build processes. Only public stage labels and test counts reach Actions.
private_stage() {
    local label=$1
    shift
    echo "Running: $label"
    local attempt=0
    while ! env -i PATH="$PATH" HOME="$HOME" USER="$USER" JAVA_HOME="$JAVA_HOME" \
        RUNNER_TEMP="$runner_temp" ANDROID_HOME="$ANDROID_HOME" ANDROID_SDK_ROOT="$ANDROID_SDK_ROOT" \
        GRADLE_USER_HOME="$GRADLE_USER_HOME" RUSTUP_TOOLCHAIN="$RUSTUP_TOOLCHAIN" CI=true \
        "$@" >"$work/$label.log" 2>&1; do
        if [[ "$label" == gradle* ]] && grep -Eqi 'Could not resolve|Could not GET|Could not HEAD|timed out|was not found in any of the following sources|Temporary failure in name resolution' "$work/$label.log"; then
            if grep -Eqi '429|too many requests' "$work/$label.log"; then
                echo "::notice::Dependency service rate limited the runner."
            elif grep -Eqi 'TLS|PKIX|SSLHandshake' "$work/$label.log"; then
                echo "::notice::Dependency service TLS failure."
            elif grep -Eqi 'status code 5[0-9]{2}' "$work/$label.log"; then
                echo "::notice::Upstream dependency service failure."
            elif grep -Eqi 'timed out|unreachable|UnknownHost|connection reset' "$work/$label.log"; then
                echo "::notice::Dependency network timeout or unreachable host."
            elif grep -Eqi 'Plugin .* was not found' "$work/$label.log"; then
                echo "::notice::Plugin marker unavailable."
            fi
            if (( attempt < 2 )); then
                attempt=$((attempt+1))
                echo "::notice::Retrying Gradle dependency resolution ($attempt of 2)."
                sleep $((attempt*20))
                continue
            fi
        fi
        # Classify only fixed public labels; do not print any private log lines.
        if [[ "$label" == gradle* ]]; then
            if grep -Eqi 'Task .* not found in project|Cannot locate tasks' "$work/$label.log"; then
                echo "::notice::Gradle diagnostic: task unavailable."
            elif grep -Eqi 'Could not resolve|Could not find .*\.|was not found in any of the following sources' "$work/$label.log"; then
                echo "::notice::Gradle diagnostic: dependency or plugin resolution."
            elif grep -Eqi 'SDK location not found|Failed to find target|Android SDK Build-Tools' "$work/$label.log"; then
                echo "::notice::Gradle diagnostic: Android SDK setup."
            elif grep -Eqi 'No space left on device|Java heap space|daemon disappeared' "$work/$label.log"; then
                echo "::notice::Gradle diagnostic: runner resources or daemon termination."
            elif grep -Eqi 'detected fatal errors|Lint found|There were failing tests' "$work/$label.log"; then
                echo "::notice::Gradle diagnostic: lint or unit-test failures."
            else
                echo "::notice::Gradle diagnostic: uncategorized configuration or compilation error."
            fi
        fi
        if [[ "$label" == *-emulator ]]; then
            # Only fixed categories and numeric test locations may leave the job.
            python3 - "$work/$label.log" <<'PY'
import re, sys
from pathlib import Path
s = Path(sys.argv[1]).read_text(errors="replace")
checks = [
    ("system image download", "curl: |FAILED open or read"),
    ("app crash", "FATAL EXCEPTION|Fatal signal|Process crashed"),
    ("device startup", "device offline|emulator: ERROR|Failed to start"),
    ("APK installation", "failed to install|INSTALL_FAILED"),
    ("activity launch", "Unexpected resumed activity"),
    ("instrumentation", "INSTRUMENTATION_|FAILURES!!!"),
    ("UI hierarchy", "absent from screen|uiautomator|Traceback"),
    ("test timeout", "TimeoutExpired|timed out"),
]
for name, pattern in checks:
    if re.search(pattern, s):
        print("::notice::Emulator diagnostic: " + name)
for kind in ("NullPointerException", "IllegalStateException", "IllegalArgumentException", "ClassCastException",
             "UnsupportedOperationException", "OutOfMemoryError", "BadTokenException", "InflateException",
             "SecurityException", "UnsatisfiedLinkError", "NoSuchMethodError", "StackOverflowError",
             "CalledFromWrongThreadException", "Resources$NotFoundException", "VerifyError", "AssertionError"):
    if kind in s:
        print("::notice::Exception category: " + kind)
for module, number in set(re.findall(r'[(](OwnerApprovalActivity|SharingUi|ReceiverActivity|ControlledAndroid|ControlledEngine|ControlledSecrets|MainActivity)[.](?:java|kt):([0-9]{1,4})[)]', s)):
    print("::notice::Component %d line %d" % (["OwnerApprovalActivity","SharingUi","ReceiverActivity","ControlledAndroid","ControlledEngine","ControlledSecrets","MainActivity"].index(module)+1,int(number)))
for match in re.finditer(r'android-appearance-smoke[.]py", line ([0-9]{1,4}), in <module>', s):
    print("::notice::Appearance test step " + str(int(match[1])))
for match in set(re.findall(r'at [a-zA-Z0-9_.$]+Test[.][^ (]+[(][A-Za-z0-9]+Test[.](?:java|kt):([0-9]{1,4})[)]', s)):
    print("::notice::Android test assertion line " + str(int(match)))
PY
        fi
        echo "::error::Private build stage failed: $label. Raw diagnostics were not exposed in this public run."
        exit 1
    done
}
private_stage rust-toolchain env -u RUSTUP_TOOLCHAIN rustup toolchain install 1.100.1 \
    --profile minimal --component rustfmt --target aarch64-linux-android --target x86_64-linux-android
private_stage android-sdk bash scripts/provision-android-sdk.sh "$ANDROID_HOME"
private_stage apk-preflight python3 scripts/test-crypto-pilot.py
private_stage protocol bash -euo pipefail -c '
  python3 scripts/check-locales.py
  cargo fmt --manifest-path native/Cargo.toml --check
  cargo test --manifest-path controlled/core/Cargo.toml --release --locked
  cargo test --manifest-path native/Cargo.toml --release --locked --lib
  cargo build --manifest-path controlled/core/Cargo.toml --release --locked --example relay_fixture
  cd controlled/relay
  npm ci --ignore-scripts
  node integration.mjs
  if test -f ../../scripts/package-previews.sh; then TEST_ACTIVATION=1 node integration.mjs; fi
'
private_stage gradle-task-graph gradle --no-daemon -p android \
    :app:assembleDebug :app:assembleDebugAndroidTest :receiver:assembleDebug --dry-run
private_stage wire-compatibility env GOTOOLCHAIN=local 'GOFLAGS=-buildvcs=false -mod=readonly -modcacherw' \
    GOPATH="$work/go-path" GOCACHE="$work/go-cache" CARGO_TARGET_DIR="$work/native-wire-target" \
    bash native/test-wire.sh
private_stage wire-cleanup rm -rf -- "$work/native-wire-target" "$work/go-cache" "$work/go-path"
private_stage rust-engine bash scripts/build-android-engine.sh
private_stage inference-engine bash scripts/build-android-ai.sh
private_stage gradle gradle --no-daemon -p android \
    :app:lintDebug :app:testDebugUnitTest :app:assembleDebug :app:assembleDebugAndroidTest \
    :receiver:lintDebug :receiver:assembleDebug :receiver:assembleDebugAndroidTest :receiver:assembleRelease
private_stage gradle-receiver-unit gradle --no-daemon -p android :receiver:testDebugUnitTest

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

receiver_release=android/receiver/build/outputs/apk/release/receiver-release-unsigned.apk
private_stage receiver-release-alignment "$bt/zipalign" -c -P 16 4 "$receiver_release"
private_stage receiver-release-jni python3 scripts/verify-receiver-native.py "$receiver_release" \
    "$ANDROID_HOME/ndk/28.2.13676358/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-nm"

if [[ -f scripts/package-previews.sh ]]; then
    private_stage gradle-owner-release gradle --no-daemon -p android :app:assembleRelease
    private_stage gradle-public-release gradle --no-daemon -p android -PcryptoPublic=true :app:assembleRelease
    private_stage preview-packages bash scripts/package-previews.sh "$dist"
elif [[ "${SOURCE_BRANCH:-main}" == main ]]; then
    echo "::error::Private source has no three-edition packaging script."
    exit 1
fi

rm -rf -- "$ANDROID_HOME/ndk/28.2.13676358" android/.chat-build native/target controlled/core/target
private_stage emulator-accelerator bash -ec 'test -c /dev/kvm; sudo chmod a+rw /dev/kvm'
private_stage owner-emulator bash scripts/android-launch-smoke.sh "$owner" android17 \
    com.mostafameesr.crypto .MainActivity "$owner_test" \
    com.mostafameesr.crypto.test/androidx.test.runner.AndroidJUnitRunner
private_stage receiver-emulator env CRYPTO_TEST_LOCAL_RELAY=1 bash scripts/android-launch-smoke.sh "$receiver" android17 \
    com.mostafameesr.crypto.receiver com.mostafameesr.crypto.ReceiverActivity "$receiver_test" \
    com.mostafameesr.crypto.receiver.test/androidx.test.runner.AndroidJUnitRunner

if [[ -f scripts/package-previews.sh ]]; then
    channel="Optimized previews. Disposable test certificates. Owner and Public share one package ID. Never uninstall a real Owner to try a preview."
else
    install -m 600 "$owner" "$dist/Crypto-Owner-debug.apk"
    install -m 600 "$receiver" "$dist/Crypto-Receiver-debug.apk"
    channel="Legacy debug previews. Never replace a production installation."
fi
{
    printf 'Source commit: %s\nChannel: %s\n' "$SOURCE_SHA" "$channel"
    printf 'PASS: local protocol and Worker fixture; Crypto v2 integrity and Go/Rust wire compatibility; lint; debug unit tests; APK IDs, signatures, and alignment.\n'
    printf 'PASS: Receiver Release alignment and recipient-only JNI exports on ARM64 and x86_64.\n'
    printf 'PASS: Android 17 emulator, including connected Receiver against isolated D1.\n'
    for role in owner receiver; do
        count=$(grep -Eo 'OK \([0-9]+ tests?\)' "$work/$role-emulator.log" | tail -n1)
        printf '%s: %s\n' "$role" "$count"
    done
} >"$dist/TEST-RESULTS.txt"
owner_count=$(grep -Eo 'OK \([0-9]+ tests?\)' "$work/owner-emulator.log" | tail -n1 | grep -Eo '[0-9]+')
receiver_count=$(grep -Eo 'OK \([0-9]+ tests?\)' "$work/receiver-emulator.log" | tail -n1 | grep -Eo '[0-9]+')
python3 "$4" "$dist" "$SOURCE_SHA" "$started_utc" "$owner_count" "$receiver_count" "$bt/aapt2" >/dev/null 2>&1 || {
    echo "::error::Could not create the private build report."
    exit 1
}
(cd "$dist" && sha256sum ./*.apk TEST-RESULTS.txt BUILD-DETAILS.json > SHA256SUMS && sha256sum --check --status SHA256SUMS)
echo "Private build and all verification stages passed."
