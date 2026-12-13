#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "${1:-}" == overlay-test ]]; then
    mkdir -p .build
    xcrun swiftc -target arm64-apple-macos26.0 -swift-version 5 -parse-as-library \
        Sources/Models.swift Sources/FilterPattern.swift Sources/TimedText.swift Sources/BarrageMotion.swift Sources/BarrageBAS.swift Sources/BarrageScript.swift Sources/BulletView.swift tests/OverlayCheck.swift -o .build/overlay-test
    exec .build/overlay-test
fi
base="${PILIPLUS_APP:-/Applications/PiliPlus.app}/Contents"
frameworks="$base/Frameworks"
headers="${MPV_INCLUDE:-/opt/homebrew/opt/mpv/include}"
build="$PWD/.build"
app="$build/PiliPlus Native.app"
target=arm64-apple-macos26.0
mkdir -p "$app/Contents/"{MacOS,Resources,Frameworks}
if [[ ! -f "$headers/mpv/render_gl.h" || ! -f "$frameworks/Mpv.framework/Mpv" ]]; then
    echo '请通过 PILIPLUS_APP 和 MPV_INCLUDE 指定 PiliPlus 应用和 libmpv 头文件目录。' >&2
    exit 1
fi
python3 - "$frameworks" "$app/Contents/Frameworks" <<'PY'
import pathlib,subprocess,sys,re,shutil
src,dst=map(pathlib.Path,sys.argv[1:])
todo=['Mpv']
seen=set()
while todo:
    module=todo.pop()
    if module in seen:
        continue
    seen.add(module)
    name=module+'.framework'
    old=src/name
    new=dst/name
    if not (new/module).exists() or (old/module).stat().st_mtime_ns!=(new/module).stat().st_mtime_ns:
        if new.exists():
            shutil.rmtree(new)
        subprocess.run(['ditto',old,new],check=True)
    deps=subprocess.check_output(['otool','-arch','arm64','-L',old/module],text=True)
    todo.extend(re.findall(r'@rpath/(\w+)\.framework/',deps))
PY
cp Info.plist "$app/Contents/"
mkdir -p "$app/Contents/Library/LaunchAgents"
cp Resources/local.piliplus.native.mac.notifications.plist "$app/Contents/Library/LaunchAgents/"
ditto Resources/Anime4K "$app/Contents/Resources/Anime4K"
cp "$base/Resources/AppIcon.icns" "$app/Contents/Resources/"
video_flags=(-O2 -Wall -fobjc-arc -fblocks)
if [[ "${1:-}" == scroll-test ]]; then video_flags+=(-DSCROLL_CHECK); fi
xcrun clang -target "$target" "${video_flags[@]}" -I"$headers" -c Player/VideoEngine.m -o "$build/VideoEngine.o"
flags=(-target "$target" -swift-version 5 -parse-as-library -import-objc-header Player/VideoEngine.h
       -F "$app/Contents/Frameworks" -framework Mpv -framework OpenGL -framework CoreVideo
       -framework CoreMedia -framework AVFoundation -framework QuartzCore -framework AppKit
       -Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
run_signed_check() {
    local binary="$1"
    shift
    local testapp="$build/verify/PiliPlus Native.app"
    mkdir -p "$(dirname "$testapp")"
    ditto "$app" "$testapp"
    cp "$binary" "$testapp/Contents/MacOS/PiliPlusNative"
    codesign -s - -f "$testapp"
    exec "$testapp/Contents/MacOS/PiliPlusNative" "$@"
}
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
        paging) checks=(tests/PagingCheck.swift tests/SpaceCheck.swift tests/PredictiveCheck.swift tests/DynamicScrollCheck.swift tests/ScrollHitCheck.swift tests/ScrollFixtures.swift);;
        panel-test) checks=(tests/PanelCheck.swift);;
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
xcrun swiftc "${flags[@]}" -O -whole-module-optimization Sources/*.swift "$build/VideoEngine.o" -o "$app/Contents/MacOS/PiliPlusNative"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
echo "$app"
