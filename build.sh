#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "${1:-}" == overlay-test ]]; then
    mkdir -p .build
    xcrun swiftc -target arm64-apple-macos26.0 -swift-version 5 -parse-as-library \
        Sources/Models.swift Sources/FilterPattern.swift Sources/TimedText.swift Sources/BarrageMotion.swift Sources/BarrageBAS.swift Sources/BarrageScript.swift Sources/BulletView.swift tests/OverlayCheck.swift -o .build/overlay-test
    exec .build/overlay-test
fi
if [[ "${1:-}" == lock-sdk ]]; then
    exec python3 tools/native_sdk.py --lock
elif [[ "${1:-}" == check-sdk ]]; then
    exec python3 tools/native_sdk.py --check
fi
build="$PWD/.build"
app="$build/PiliPaw.app"
target=arm64-apple-macos26.0
mkdir -p "$app/Contents/"{MacOS,Resources,Frameworks}
headers="$(python3 tools/native_sdk.py)"
cp Info.plist "$app/Contents/"
cp Resources/PiliPawTemplate.svg "$app/Contents/Resources/"
xcrun swift tools/AppIcon.swift "$build/AppIcon.iconset"
iconutil -c icns "$build/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
mkdir -p "$app/Contents/Library/LaunchAgents"
cp Resources/local.piliplus.native.mac.notifications.plist "$app/Contents/Library/LaunchAgents/"
ditto Resources/Anime4K "$app/Contents/Resources/Anime4K"
video_flags=(-O2 -Wall -fobjc-arc -fblocks)
if [[ "${1:-}" == scroll-test || ( "${1:-}" == engine-test && "${3:-}" == --throughput ) ]]; then
    video_flags+=(-DSCROLL_CHECK)
fi
xcrun clang -target "$target" "${video_flags[@]}" -I"$headers" -c Player/VideoEngine.m -o "$build/VideoEngine.o"
flags=(-target "$target" -swift-version 5 -parse-as-library -import-objc-header Player/VideoEngine.h
       -F "$app/Contents/Frameworks" -framework Mpv -framework OpenGL -framework CoreVideo
       -framework CoreMedia -framework AVFoundation -framework QuartzCore -framework AppKit
       -Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
if [[ "${1:-}" == engine-test ]]; then
    shift
    xcrun clang -target "$target" -O2 -Wall -fobjc-arc -fblocks -IPlayer -F "$app/Contents/Frameworks" \
        -framework Mpv -framework OpenGL -framework CoreVideo -framework CoreMedia -framework CoreImage \
        -framework AVFoundation -framework QuartzCore -framework AppKit -framework Foundation \
        -Wl,-rpath,"$app/Contents/Frameworks" tests/EngineCheck.m "$build/VideoEngine.o" -o "$build/engine-test"
    exec "$build/engine-test" "$@"
fi
sign_test_app() {
    local binary="$1"
    local testapp="$2"
    mkdir -p "$(dirname "$testapp")"
    ditto "$app" "$testapp"
    cp "$binary" "$testapp/Contents/MacOS/PiliPaw"
    if [[ -n "${3:-}" ]]; then
        plutil -replace CFBundleIdentifier -string "$3" "$testapp/Contents/Info.plist"
    fi
    codesign -s - -f "$testapp"
}
run_signed_check() {
    local testapp="$build/verify/PiliPaw.app"
    sign_test_app "$1" "$testapp"
    shift
    exec "$testapp/Contents/MacOS/PiliPaw" "$@"
}
if [[ "${1:-}" == memory-test ]]; then
    shift
    xcrun swiftc "${flags[@]}" -O -whole-module-optimization -DCONTRACT_CHECK \
        Sources/*.swift tests/PanelCheck.swift tests/CommentMediaCheck.swift tests/MentionCheck.swift tests/PlayerFeatureCheck.swift tests/WorkspaceCheck.swift "$build/VideoEngine.o" -o "$build/memory-test"
    testapp="$build/verify-memory/PiliPaw.app"
    sign_test_app "$build/memory-test" "$testapp"
    exec python3 tests/MemoryStream.py "$testapp" "$@"
fi
if [[ "${1:-}" == scroll-test ]]; then
    xcrun swiftc "${flags[@]}" -Xlinker -rpath -Xlinker "$app/Contents/Frameworks" \
        -O -whole-module-optimization -DCONTRACT_CHECK -DSCROLL_CHECK Sources/*.swift tests/ScrollCheck.swift tests/ScrollPlayback.swift tests/ScrollStalls.swift tests/GridCheck.swift tests/ScrollFixtures.swift tests/FeedSwitchCheck.swift "$build/VideoEngine.o" -o "$build/scroll-test"
    shift
    if [[ " $* " == *" --4k-online "* ]]; then
        run_signed_check "$build/scroll-test" "$@"
    fi
    exec "$build/scroll-test" "$@"
fi
if [[ "${1:-}" =~ ^(settings-test|upgrade|paging|panel-test|contracts|comic-test|audio-test|cast-test|barrage|catalog|offline|export-test|motion-test|hit-test|navigation|player-input|recommendations)$ ]]; then
    kind="$1"
    shift
    case "$kind" in
        settings-test) checks=(tests/SettingsCheck.swift);;
        upgrade) checks=(tests/UpgradeCheck.swift);;
        paging) checks=(tests/PagingCheck.swift tests/DiscussionCheck.swift tests/SpaceCheck.swift tests/PredictiveCheck.swift tests/DynamicScrollCheck.swift tests/ScrollHitCheck.swift tests/ScrollFixtures.swift);;
        panel-test)
            # The window lifecycle test runs NativeApp outside the app bundle.
            cp Resources/PiliPawTemplate.svg "$build/"
            checks=(tests/PanelCheck.swift tests/CommentMediaCheck.swift tests/MentionCheck.swift tests/PlayerFeatureCheck.swift tests/WorkspaceCheck.swift);;
        comic-test) checks=(tests/ComicCheck.swift);;
        audio-test) checks=(tests/AudioCheck.swift);;
        contracts) checks=(tests/ContractCheck.swift tests/SocialCheck.swift tests/WebDAVCheck.swift tests/LoadingCheck.swift tests/InboxCheck.swift tests/RevisionCheck.swift tests/PointerCheck.swift);;
        cast-test) checks=(tests/BarrageCast.swift);;
        barrage) checks=(tests/BarrageCheck.swift);;
        catalog) checks=(tests/CatalogCheck.swift);;
        offline) checks=(tests/OfflineCheck.swift);;
        export-test) checks=(tests/OfflineExportCheck.swift);;
        motion-test) checks=(tests/BarrageAnimation.swift);;
        hit-test) checks=(tests/BarrageHitCheck.swift);;
        player-input) checks=(tests/PlayerInputCheck.swift);;
        navigation) checks=(tests/NavigationCheck.swift);;
        recommendations) checks=(tests/RecommendationCheck.swift);;
    esac
    xcrun swiftc "${flags[@]}" -Xlinker -rpath -Xlinker "$app/Contents/Frameworks" \
        -j 5 -DCONTRACT_CHECK Sources/*.swift "${checks[@]}" "$build/VideoEngine.o" -o "$build/$kind"
    if [[ "$kind" == panel-test && "${1:-}" == --dynamic-media ]]; then
        # Standalone SwiftUI text links require a foreground key window.
        media_app="$build/verify-media/MediaTest.app"
        sign_test_app "$build/$kind" "$media_app" local.piliplus.check.media
        snapshots="${PILI_COMMENT_SNAPSHOTS:-$PWD/test-results/dynamic-media}"
        mkdir -p "$snapshots"
        # The open utility requires a new path for each output file.
        run="$(mktemp -d "$build/media-check.XXXXXX")"
        output="$run/stdout"
        trap 'rm -f "$output" "$output.err"; rmdir "$run"' EXIT
        open -nW --env "PILI_COMMENT_SNAPSHOTS=$snapshots" --stdout "$output" --stderr "$output.err" \
            "$media_app" --args "$@" -incognito YES -mediaKeys NO
        cat "$output" "$output.err"
        grep -q '^PASS dynamic media$' "$output"
        exit 0
    fi
    if [[ "$kind" =~ ^(paging|panel-test|contracts|audio-test)$ && "${1:-}" == --signed-in ]]; then
        run_signed_check "$build/$kind" "$@"
    fi
    exec "$build/$kind" "$@"
fi
if [[ "${1:-}" == test ]]; then
    check_optimization=(-Onone)
    if [[ "${PILIPLUS_SMOKE_OPTIMIZED:-}" == 1 ]]; then
        check_optimization=(-O -whole-module-optimization)
    fi
    xcrun swiftc "${flags[@]}" -Xlinker -rpath -Xlinker "$app/Contents/Frameworks" \
        -j 5 "${check_optimization[@]}" -DCONTRACT_CHECK Sources/*.swift tests/Smoke.swift tests/CatalogRead.swift tests/SocialRead.swift "$build/VideoEngine.o" -o "$build/smoke"
    shift
    if [[ "${1:-}" == --signed-in || "${2:-}" == --shader ]]; then
        run_signed_check "$build/smoke" "$@"
    fi
    exec "$build/smoke" "$@"
fi
xcrun swiftc "${flags[@]}" -O -whole-module-optimization Sources/*.swift "$build/VideoEngine.o" -o "$app/Contents/MacOS/PiliPaw"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
echo "$app"
