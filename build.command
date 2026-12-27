#!/bin/zsh
set -eu
umask 077
cd "$(dirname "$0")"
export CLANG_MODULE_CACHE_PATH="$PWD/.local/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.local/modules"
export SWIFT_MODULE_CACHE_PATH="$PWD/.local/modules"
mkdir -p .local/modules Artifacts
test -f Device.local.plist || { echo '缺少配对文件 Device.local.plist。请查看 README.md。';exit 2; }
/usr/bin/plutil -lint Resources/Info.plist Resources/Audio.entitlements Device.local.plist
profile=release
export AIR6_OPUS_TRIAL=0
if [[ "${1:-}" == "--opus" ]]; then
    test -r /opt/homebrew/opt/opus/lib/libopus.a || { echo '缺少本机 libopus 静态库。';exit 3; }
    export AIR6_OPUS_TRIAL=1
fi
if [[ "${1:-}" == "--debug" ]]; then profile=debug; fi
swiftArgs=(--cache-path .local/pmcache --config-path .local/pmconfig --security-path .local/pmsecurity)
if [[ -n "${LOCAL_BUILD_NO_NESTED_SANDBOX:-}" ]]; then swiftArgs+=(--disable-sandbox);fi
/usr/bin/xcrun swift build "${swiftArgs[@]}" --configuration "$profile"
bin=$(/usr/bin/xcrun swift build "${swiftArgs[@]}" --configuration "$profile" --show-bin-path)/Air6Phone
test -x "$bin"
app="$PWD/Artifacts/${profile}/Air6 Phone Beta.app"
if [[ -L "$app" || -L "$app/Contents" || -L "$app/Contents/MacOS" || -L "$app/Contents/Resources" ]];then exit 1;fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
/usr/bin/install -m 700 "$bin" "$app/Contents/MacOS/Air6Phone"
/usr/bin/install -m 600 Resources/Info.plist "$app/Contents/Info.plist"
if [[ "$AIR6_OPUS_TRIAL" == 1 ]];then
    /usr/bin/plutil -replace LSMinimumSystemVersion -string 26.0 "$app/Contents/Info.plist"
fi
/usr/bin/install -m 600 Device.local.plist "$app/Contents/Resources/Device.plist"
/usr/bin/install -m 600 Resources/Opus-LICENSE.txt Resources/AppIcon.icns "$app/Contents/Resources/"
/usr/bin/codesign --force --sign - --options runtime --entitlements Resources/Audio.entitlements --timestamp=none "$app"
/usr/bin/codesign --verify --strict --verbose=2 "$app"
echo "$app"
