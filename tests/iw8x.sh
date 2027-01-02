#!/bin/bash
# Isolated test suite for kit/iw8x.sh (MSI validation, WebView2 /ping recovery,
# MSI installation, CrossArch launch env & dylibs, game_dx12_ship_replay.exe
# libmw19-crossarch-arm64.dylib activation, stop, and uninstall).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}
tmp=$(cd -- "$(mktemp -d "${TMPDIR:-/tmp}/iw8x-test.XXXXXX")" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

bash -n "$kit/iw8x.sh"
[ -x "$kit/iw8x.sh" ] || { echo "FAIL: kit/iw8x.sh must be executable" >&2; exit 1; }

# Prepare isolated kit + SIL_HOME + GPTK 4 CrossArch fixture + pre-staged engine signature
f_home="$tmp/user-home"
sil="$f_home/Library/Application Support/Siliconium"
test_kit="$tmp/kit"
gptk="$sil/cache/gptk4"
eng="$sil/cache/iw8x-crossarch-engine"
game_dir="$tmp/MW19-Replay"

mkdir -p "$f_home/.Trash" "$f_home/Desktop" "$f_home/Downloads" "$f_home/Documents" "$sil/cache" "$sil/logs" "$game_dir" \
  "$test_kit/tools" "$test_kit/payload/bo7" "$test_kit/payload/mw19" "$test_kit/payload/iw8x" "$test_kit/payload/dx12" "$test_kit/payload/mw4" \
  "$gptk/D3DMetal.framework/Versions/A" "$gptk/CrossArchitecture.framework/Versions/A" \
  "$gptk/external" "$gptk/wine/aarch64-unix" "$gptk/wine/aarch64-windows" \
  "$eng/bin" "$eng/lib/wine/aarch64-unix/wine.app" "$eng/lib/wine/aarch64-windows" "$eng/lib/external"

cp "$kit/iw8x.sh" "$kit/uninstall.sh" "$test_kit/"
cp "$kit/tools/"{migrate.sh,dx12-common.sh,dx12-display.sh,crossarch-engine.sh,crossarch-controllers.sh,crossarch-prefix.sh,external-drives.sh,wine-folders.sh,digest.sh,dl-progress.sh} "$test_kit/tools/"
chmod 755 "$test_kit/iw8x.sh" "$test_kit/uninstall.sh"

printf 'ov\n' > "$test_kit/payload/bo7/crossarch-overlay.tar.xz"
cp "$kit/payload/mw19/libmw19-crossarch-arm64.dylib" "$kit/payload/mw19/mw19-settings-guard.exe" "$test_kit/payload/mw19/"
cp "$kit/payload/iw8x/libiw8x-wv2-present-arm64.dylib" "$test_kit/payload/iw8x/"
cp "$kit/payload/dx12/"{libdx12-direct-scanout-arm64.dylib,libdx12-reflex-sleep-arm64.dylib} "$test_kit/payload/dx12/"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/libdx12-shader-cache-arm64.dylib" \
  -Wl,-weak_library,"$kit/tools/libCoreFSCache.tbd" \
  -o "$test_kit/payload/dx12/libdx12-shader-cache-arm64.dylib" "$kit/tools/dx12-shader-cache-arm64.c"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/libdx12-metal4-opt-arm64.dylib" \
  -o "$test_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" \
  "$kit/tools/dx12-metal4-opt-arm64.c" "$kit/tools/dx12-metal4-opt-arm64.S"
codesign -fs - "$test_kit/payload/dx12/libdx12-shader-cache-arm64.dylib" \
  "$test_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib" >/dev/null 2>&1

printf 'D3DMetal-4.0b4\n' > "$gptk/VERSION"
printf 'stub\n' > "$gptk/D3DMetal.framework/Versions/A/D3DMetal"
printf 'stub\n' > "$gptk/CrossArchitecture.framework/Versions/A/CrossArchitecture"
printf 'stub\n' > "$gptk/external/libd3dshared.dylib"
printf 'stub\n' > "$gptk/wine/aarch64-unix/libcrossarchitecture.so"
printf 'stub\n' > "$gptk/wine/aarch64-windows/libcrossarchitecture.dll"
printf 'stub\n' > "$gptk/wine/aarch64-windows/d3d12.dll"
printf 'stub\n' > "$gptk/wine/aarch64-windows/d3d12core.dll"
printf 'stub\n' > "$gptk/wine/aarch64-windows/dxgi.dll"
printf 'stub\n' > "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll"

# Link GPTK4 artifacts into pre-staged engine & compute exact .sil-iw8x-ca-sig so offline test skips network download
ln -sfn "$gptk/CrossArchitecture.framework" "$eng/lib/external/CrossArchitecture.framework"
ln -sfn "$gptk/D3DMetal.framework" "$eng/lib/external/D3DMetal.framework"
ln -sfn "$gptk/external/libd3dshared.dylib" "$eng/lib/wine/aarch64-unix/d3d12.so"
cp "$gptk/wine/aarch64-unix/libcrossarchitecture.so" "$eng/lib/wine/aarch64-unix/"
cp "$gptk/wine/aarch64-windows/"*.dll "$eng/lib/wine/aarch64-windows/"
printf 'ntdll\n' > "$eng/lib/wine/aarch64-unix/ntdll.so"
printf 'SDL_Init\n' > "$eng/lib/wine/aarch64-unix/winebus.so"

. "$test_kit/tools/digest.sh"
. "$test_kit/tools/crossarch-engine.sh"
ver_txt=$(cat "$gptk/VERSION")
sig_hdr="iw8x-ca-v1"$'\n'"${SIL_CA_WINE_SHA256}"$'\n'"${ver_txt}"$'\n'
sil_ca_engine_sig "$sig_hdr" \
  "$test_kit/payload/bo7/crossarch-overlay.tar.xz" \
  "$gptk/external/libd3dshared.dylib" \
  "$gptk/wine/aarch64-unix/libcrossarchitecture.so" \
  "$gptk/wine/aarch64-windows/libcrossarchitecture.dll" \
  "$gptk/wine/aarch64-windows/d3d12.dll" \
  "$gptk/wine/aarch64-windows/d3d12core.dll" \
  "$gptk/wine/aarch64-windows/dxgi.dll" \
  "$gptk/wine/aarch64-windows/nvngx-on-metalfx.dll" \
  "$gptk/CrossArchitecture.framework/Versions/A/CrossArchitecture" > "$eng/.sil-iw8x-ca-sig"

# Mock wineserver & compiled arm64 mock wine (so DYLD_INSERT_LIBRARIES loads real arm64 dylibs!)
export IW8X_TEST_LOG="$tmp/wine-calls.log"
: > "$IW8X_TEST_LOG"

cat > "$eng/bin/wineserver" <<'WS'
#!/bin/bash
printf 'ws:%s\n' "$*" >> "$IW8X_TEST_LOG"
exit 0
WS
chmod 755 "$eng/bin/wineserver"

cat > "$tmp/mock_wine.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static const char *ge(const char *k) { const char *v = getenv(k); return v ? v : ""; }

static void mkdirp(const char *path) {
    char tmp[1024];
    snprintf(tmp, sizeof(tmp), "%s", path);
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') { *p = '\0'; mkdir(tmp, 0755); *p = '/'; }
    }
    mkdir(tmp, 0755);
}

int main(int argc, char **argv) {
    const char *logp = ge("IW8X_TEST_LOG");
    FILE *f = fopen(logp, "a");
    if (f) {
        fprintf(f, "wine:");
        for (int i = 1; i < argc; i++) fprintf(f, "%s%s", i > 1 ? " " : "", argv[i]);
        fprintf(f, "|wv2=%s|ov=%s|app=%s|m4exe=%s|dsexe=%s|rfexe=%s|scexe=%s|cache=%s|nan=%s,%s|pi=%s|rtz=%s|rgb32=%s|bink=%s,%s|ready=%s|dyld=%s\n",
                ge("WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS"),
                ge("WINEDLLOVERRIDES"), ge("SIL_REFLEX_APP"),
                ge("SIL_METAL4_OPT_EXE"), ge("SIL_DIRECT_SCANOUT_EXE"),
                ge("SIL_REFLEX_EXE"), ge("SIL_MTL_CACHE_EXE"),
                ge("DIRHELPER_USER_DIR_SUFFIX"),
                ge("D3DM_SAMPLE_NAN_TO_ZERO"), ge("D3DM_FLUSH_POS_INF_TO_NAN"),
                ge("D3DM_POSITION_INVARIANCE"), ge("D3DM_FORCE_RTZ_TEXWRITE"),
                ge("D3DM_SUPPORT_RGB32_TYPED_BUFFERS"),
                ge("MW19_BINK_FIX"), ge("MW19_BINK_SYNC_ONLY"),
                ge("SIL_IW8X_READY_FILE"), ge("DYLD_INSERT_LIBRARIES"));
        fclose(f);
    }
    const char *pfx = ge("WINEPREFIX");
    if (argc > 2 && strcmp(argv[1], "regedit") == 0) {
        const char *reg_dump = ge("IW8X_TEST_REG_DUMP");
        if (reg_dump[0] != '\0') {
            char src[1024];
            const char *leaf = strrchr(argv[2], '\\');
            snprintf(src, sizeof(src), "%s/drive_c/%s", pfx, leaf ? leaf + 1 : argv[2]);
            FILE *in = fopen(src, "rb");
            FILE *out = fopen(reg_dump, "wb");
            if (in && out) {
                char buf[4096];
                size_t n;
                while ((n = fread(buf, 1, sizeof(buf), in)) > 0) fwrite(buf, 1, n, out);
            }
            if (in) fclose(in);
            if (out) fclose(out);
        }
        return 0;
    }
    if (argc > 1 && strcmp(argv[1], "wineboot") == 0) {
        char p[1024], desk_link[1024], host_desk[1024];
        snprintf(p, sizeof(p), "%s/drive_c/windows/system32", pfx); mkdirp(p);
        snprintf(p, sizeof(p), "%s/drive_c/users/crossover", pfx); mkdirp(p);
        snprintf(p, sizeof(p), "%s/dosdevices", pfx); mkdirp(p);
        /* Simulate Wine's default Desktop symlink to $HOME/Desktop so we test symlink breaking. */
        snprintf(host_desk, sizeof(host_desk), "%s/Desktop", ge("HOME"));
        snprintf(desk_link, sizeof(desk_link), "%s/drive_c/users/crossover/Desktop", pfx);
        unlink(desk_link);
        (void)symlink(host_desk, desk_link);
        snprintf(p, sizeof(p), "%s/system.reg", pfx);
        FILE *r = fopen(p, "w"); if (r) { fputs("WINE REGISTRY Version 2\n", r); fclose(r); }
        snprintf(p, sizeof(p), "%s/user.reg", pfx);
        r = fopen(p, "w"); if (r) { fputs("WINE REGISTRY Version 2\n", r); fclose(r); }
        return 0;
    }
    if (argc > 1 && strcmp(argv[1], "C:\\users\\Public\\Downloads\\wv2-setup.exe") == 0) {
        /* Simulate WebView2 installer writing EdgeWebView files + registry pv,
         * then hanging indefinitely like MicrosoftEdgeUpdate.exe /ping! */
        char d1[1024], f1[1024], f2[1024], regp[1024];
        snprintf(d1, sizeof(d1), "%s/drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application/131.0.0.1/EBWebView/x64", pfx);
        mkdirp(d1);
        snprintf(f1, sizeof(f1), "%s/EmbeddedBrowserWebView.dll", d1);
        FILE *fp = fopen(f1, "wb"); if (fp) { fputs("MZ-wv2-dll", fp); fclose(fp); }
        snprintf(f2, sizeof(f2), "%s/drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application/131.0.0.1/msedgewebview2.exe", pfx);
        fp = fopen(f2, "wb"); if (fp) { fputs("MZ-wv2-exe", fp); fclose(fp); }
        snprintf(regp, sizeof(regp), "%s/system.reg", pfx);
        fp = fopen(regp, "a");
        if (fp) {
            fputs("\n[Software\\\\WOW6432Node\\\\Microsoft\\\\EdgeUpdate\\\\Clients\\\\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}]\n\"pv\"=\"131.0.0.1\"\n", fp);
            fclose(fp);
        }
        sleep(60);
        return 0;
    }
    if (argc > 1 && strcmp(argv[1], "msiexec") == 0) {
        char d1[1024], exe[1024];
        snprintf(d1, sizeof(d1), "%s/drive_c/Program Files/IW8x", pfx);
        mkdirp(d1);
        snprintf(exe, sizeof(exe), "%s/IW8x.exe", d1);
        FILE *fp = fopen(exe, "wb"); if (fp) { fputs("MZ-iw8x-exe", fp); fclose(fp); }
        return 0;
    }
    if (argc > 1 && strcmp(argv[1], "C:\\Program Files\\IW8x\\IW8x.exe") == 0) {
        const char *spawn_game = ge("IW8X_TEST_SPAWN_GAME_BIN");
        if (spawn_game[0] != '\0') {
            /* Keep launcher alive before, during, and after external-drive game process. */
            usleep(150000);
            pid_t child = fork();
            if (child == 0) {
                (void)chdir("/tmp");
                execl(spawn_game, "D:\\ExternalGames\\IW8x\\game_dx12_ship_replay.exe", (char *)NULL);
                _exit(127);
            }
            if (child > 0) {
                int st = 0;
                waitpid(child, &st, 0);
                /* Stay alive briefly after game exits so deferred display restore can fire while launcher is open. */
                usleep(250000);
            }
        }
        return 0;
    }
    return 0;
}
EOF
clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 \
  -o "$eng/bin/wine" "$tmp/mock_wine.c"
codesign -fs - "$eng/bin/wine" >/dev/null 2>&1

run_iw8x() {
  env HOME="$f_home" SIL_HOME="$sil" SIL_TEST_MODE=1 \
    IW8X_ARCH=arm64 IW8X_MACOS_VERSION=27.3 IW8X_OS_BUILD=26C62 \
    IW8X_DISPLAY_MODE=0 SIL_DISPLAYMODE_BIN=/nonexistent SIL_GAMEPOLICYCTL_BIN=/nonexistent \
    "$test_kit/iw8x.sh" "$@"
}

# 1. MSI validation rejects missing, dir, symlink, empty, and non-OLE files
if run_iw8x install "$tmp/missing.msi" >/dev/null 2>"$tmp/err"; then exit 1; fi
grep -Fq 'not found' "$tmp/err"
mkdir -p "$tmp/msi-dir"
if run_iw8x install "$tmp/msi-dir" >/dev/null 2>"$tmp/err"; then exit 1; fi
: > "$tmp/empty.msi"
if run_iw8x install "$tmp/empty.msi" >/dev/null 2>"$tmp/err"; then exit 1; fi
printf 'NOT_AN_MSI_FILE_HEADER' > "$tmp/bad.msi"
if run_iw8x install "$tmp/bad.msi" >/dev/null 2>"$tmp/err"; then exit 1; fi
grep -Fq 'not a valid Windows Installer (.msi)' "$tmp/err"
/usr/bin/python3 -I -c 'open(__import__("sys").argv[1], "wb").write(b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1" + b"\x00" * 64)' "$tmp/IW8x.msi"
ln -s "$tmp/IW8x.msi" "$tmp/link.msi"
if run_iw8x install "$tmp/link.msi" >/dev/null 2>"$tmp/err"; then exit 1; fi
grep -Fq 'symbolic link' "$tmp/err"
echo "PASS 1: IW8x MSI validation rejects missing, dir, empty, symlink, and non-OLE files"

# 2. Launch before install fails cleanly with Discord instruction
if run_iw8x launch >/dev/null 2>"$tmp/err"; then exit 1; fi
grep -Fq 'IW8x is not installed yet' "$tmp/err"
echo "PASS 2: IW8x launch fails closed before installation"

# 3. Install with mock WebView2 (/ping hang recovery) + msiexec INSTALLED_WEBVIEW2_VERSION=1
printf 'MZ-fake-wv2-installer' > "$tmp/wv2.exe"
export IW8X_TEST_REG_DUMP="$tmp/captured-setup.reg"
SIL_IW8X_WEBVIEW2_INSTALLER="$tmp/wv2.exe" run_iw8x install "$tmp/IW8x.msi" >"$tmp/inst.out"
grep -Fq 'Installing Microsoft Edge WebView2 Runtime' "$tmp/inst.out"
grep -Fq 'Installing IW8x' "$tmp/inst.out"
grep -Fq 'IW8x installed.' "$tmp/inst.out"
test -s "$sil/prefix-iw8x-crossarch/drive_c/Program Files/IW8x/IW8x.exe"
test ! -e "$sil/prefix-iw8x-crossarch/drive_c/users/Public/Downloads/IW8x-install.msi"
test ! -e "$sil/prefix-iw8x-crossarch/drive_c/users/Public/Downloads/wv2-setup.exe"
grep -Fq 'wine:C:\users\Public\Downloads\wv2-setup.exe /silent /install|' "$IW8X_TEST_LOG"
grep -Fq 'wine:msiexec /i C:\users\Public\Downloads\IW8x-install.msi /qn INSTALLED_WEBVIEW2_VERSION=1|' "$IW8X_TEST_LOG"
grep -Fq 'ws:-k' "$IW8X_TEST_LOG"
grep -Fq '[HKEY_LOCAL_MACHINE\Software\Policies\Microsoft\Edge\WebView2\AdditionalBrowserArguments]' "$IW8X_TEST_REG_DUMP"
grep -Fq '[HKEY_CURRENT_USER\Software\Policies\Microsoft\Edge\WebView2\AdditionalBrowserArguments]' "$IW8X_TEST_REG_DUMP"
grep -Fq '"IW8x.exe"="--no-sandbox --disable-gpu-sandbox --disable-direct-composition --use-gl=angle --use-angle=swiftshader --enable-unsafe-swiftshader"' "$IW8X_TEST_REG_DUMP"
grep -Fq '"*"="--no-sandbox --disable-gpu-sandbox --disable-direct-composition --use-gl=angle --use-angle=swiftshader --enable-unsafe-swiftshader"' "$IW8X_TEST_REG_DUMP"
status_out=$(run_iw8x status)
echo "$status_out" | grep -Fxq 'installed=1'
echo "$status_out" | grep -Fxq 'webview2=1'
echo "PASS 3: IW8x install stages WebView2 (recovers from /ping hang), writes WebView2 policy registry keys, and installs MSI with INSTALLED_WEBVIEW2_VERSION=1"

# 4. Launch verifies WebView2 args, xinput9_1_0=n,b, vulkan-1=n;winevulkan=;dcomp=, SIL_*_EXE, DYLD_INSERT_LIBRARIES (incl. IW8X_WV2_PRESENT=0), and IW8X_DIR symlink
: > "$IW8X_TEST_LOG"
IW8X_DIR="$game_dir" run_iw8x launch >"$tmp/launch.out"
test -L "$sil/prefix-iw8x-crossarch/drive_c/iw8x-game"
[ "$sil/prefix-iw8x-crossarch/drive_c/iw8x-game" -ef "$game_dir" ]
launch_line=$(grep -F 'wine:C:\Program Files\IW8x\IW8x.exe|' "$IW8X_TEST_LOG" | head -n1)
echo "$launch_line" | grep -Fq -- '--disable-direct-composition'
echo "$launch_line" | grep -Fq -- '--use-angle=swiftshader'
echo "$launch_line" | grep -Fq -- '--enable-unsafe-swiftshader'
echo "$launch_line" | grep -Fq -- '--no-sandbox'
echo "$launch_line" | grep -Fq 'xinput9_1_0=n,b;'
echo "$launch_line" | grep -Fq 'version=n,b;'
echo "$launch_line" | grep -Fq 'd3d12,d3d12core,d3d11,d3d10,dxgi,ucrtbase=b'
echo "$launch_line" | grep -Fq 'vulkan-1=n;winevulkan=;dcomp=;libxess='
! echo "$launch_line" | grep -Fq 'winebrowser.exe='
echo "$launch_line" | grep -Fq '|app=iw8x|'
echo "$launch_line" | grep -Fq '|m4exe=game_dx12_ship_replay.exe,ModernWarfare.exe|'
echo "$launch_line" | grep -Fq '|dsexe=game_dx12_ship_replay.exe,ModernWarfare.exe|'
echo "$launch_line" | grep -Fq '|rfexe=game_dx12_ship_replay.exe,ModernWarfare.exe|'
echo "$launch_line" | grep -Fq '|scexe=game_dx12_ship_replay.exe,ModernWarfare.exe|'
# Expected generation-aware nan/pi defaults: Apple7 M1 (gen<=1) uses nan00/pi0; M2+ (gen>=2) uses nan11/pi1.
host_brand=$(/usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null || true)
exp_nan="0,0"; exp_pi="0"; exp_nan_tag="nan00.pi0"
if [[ "$host_brand" =~ Apple[[:space:]]+M([0-9]+) ]] && [ "${BASH_REMATCH[1]}" -ge 2 ]; then
  exp_nan="1,1"; exp_pi="1"; exp_nan_tag="nan11.pi1"
fi
echo "$launch_line" | grep -Fq "|cache=io.siliconium.iw8x.crossarch.mtl0.bc1.${exp_nan_tag}.rtz0.rgb0.fnf1."
! echo "$launch_line" | grep -Fq '.sbm100.'
echo "$launch_line" | grep -Fq "|nan=${exp_nan}|pi=${exp_pi}|rtz=|rgb32=|bink=1,1|"
echo "$launch_line" | grep -Fq "|ready=$sil/cache/iw8x-crossarch/wv2-ready|"
echo "$launch_line" | grep -Fq 'libmw19-crossarch-arm64.dylib'
echo "$launch_line" | grep -Fq 'libiw8x-wv2-present-arm64.dylib'
echo "$launch_line" | grep -Fq 'libdx12-direct-scanout-arm64.dylib'
echo "$launch_line" | grep -Fq 'libdx12-metal4-opt-arm64.dylib'
echo "$launch_line" | grep -Fq 'libdx12-reflex-sleep-arm64.dylib'
echo "$launch_line" | grep -Fq 'libdx12-shader-cache-arm64.dylib'
grep -Fq 'wv2_present=1' "$sil/logs/iw8x.log"
grep -Fq 'rtz=0 rgb32=0 sbm=off coh=off' "$sil/logs/iw8x.log"
grep -Fq 'binkfix=1 bink_sync_only=1' "$sil/logs/iw8x.log"
test ! -e "$sil/cache/iw8x-crossarch/launch.pid"

# Verify opt-ins & opt-outs: IW8X_WV2_PRESENT=0, IW8X_STAGE_BC=1, IW8X_D3DM_FORCE_RTZ_TEXWRITE=1, IW8X_D3DM_RGB32_TYPED_BUFFERS=1, IW8X_BINK_SYNC_ONLY=0
: > "$IW8X_TEST_LOG"
IW8X_WV2_PRESENT=0 IW8X_STAGE_BC=1 IW8X_D3DM_FORCE_RTZ_TEXWRITE=1 IW8X_D3DM_RGB32_TYPED_BUFFERS=1 IW8X_BINK_SYNC_ONLY=0 run_iw8x launch >"$tmp/launch-nopres.out"
launch_nopres=$(grep -F 'wine:C:\Program Files\IW8x\IW8x.exe|' "$IW8X_TEST_LOG" | head -n1)
! echo "$launch_nopres" | grep -Fq 'libiw8x-wv2-present-arm64.dylib'
echo "$launch_nopres" | grep -Fq "|nan=${exp_nan}|pi=${exp_pi}|rtz=1|rgb32=1|bink=1,0|"
echo "$launch_nopres" | grep -Fq '.rtz1.rgb1.fnf1.sbm100.'
grep -Fq 'wv2_present=0' "$sil/logs/iw8x.log"
grep -Fq 'bink_sync_only=0' "$sil/logs/iw8x.log"

: > "$IW8X_TEST_LOG"
IW8X_D3DM_FAST_IR=1 run_iw8x launch >"$tmp/launch-fastir.out"
launch_fastir=$(grep -F 'wine:C:\Program Files\IW8x\IW8x.exe|' "$IW8X_TEST_LOG" | head -n1)
echo "$launch_fastir" | grep -Fq '|nan=0,0|pi=0|rtz=|rgb32=|'
echo "$launch_fastir" | grep -Fq '.bc0.nan00.pi0.rtz0.rgb0.fnf0.'
echo "PASS 4: IW8x launch sets M1-M5+ D3DMetal stability triad (nan/pi/rtz/rgb32 + cache isolation), Bink sync-only, SIL_IW8X_READY_FILE, WebView2 args, all 6 dylibs, and C:\\iw8x-game link"

# 5. Verify libmw19-crossarch-arm64.dylib matches game_dx12_ship_replay.exe and ignores IW8x.exe / iw8-mod.exe
mw19_dylib="$kit/payload/mw19/libmw19-crossarch-arm64.dylib"
mkdir -p "$tmp/ca_ok"
cat > "$tmp/fake_ca.S" <<'EOF'
.text
.p2align 4
.globl _fake_get_ep
_fake_get_ep:
    .rept 15
        nop
    .endr
    ldr w8, [x0]
    cbz w8, .Lren
    cmp w8, #1
    b.ne .Lerr
    mov w9, #2
    str w9, [x0, #0x18]
    str wzr, [x0, #0x14]
    mov w0, #0
    ret
.Lren:
    mov w9, #3
    str w9, [x0, #0x18]
    str wzr, [x0, #0x14]
    mov w0, #0
    ret
.Lerr:
    mov w9, #1
    str w9, [x0, #0x14]
    mov w0, #0
    ret
.section __DATA_CONST,__const
.p2align 3
.globl ___wine_unix_call_funcs
___wine_unix_call_funcs:
    .quad 0, 0, 0, 0, _fake_get_ep, 0
EOF
clang -arch arm64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/winecoreaudio.so" \
  -o "$tmp/ca_ok/winecoreaudio.so" "$tmp/fake_ca.S"
codesign -fs - "$tmp/ca_ok/winecoreaudio.so" >/dev/null 2>&1
cat > "$tmp/ca_probe.c" <<'EOF'
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
typedef unsigned int (*unix_fn)(void *);
typedef struct { uint32_t flow, pad; void *endpoints; uint32_t size, result, num, default_idx; } Params;
int main(void) {
    void *h = dlopen(getenv("FAKE_CA"), RTLD_NOW);
    if (!h) return 11;
    unix_fn *tbl = (unix_fn *)dlsym(h, "__wine_unix_call_funcs");
    if (!tbl || !tbl[4]) return 12;
    Params cap = { .flow = 1, .result = 0xdeadbeefU, .num = 99 };
    unsigned int rc = tbl[4](&cap);
    printf("CA rc=%u cap_num=%u\n", rc, cap.num);
    return 0;
}
EOF
clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 -o "$tmp/ca_probe" "$tmp/ca_probe.c"
codesign -fs - "$tmp/ca_probe" >/dev/null 2>&1

# Activates on game_dx12_ship_replay.exe (default IW8X mic=0 -> cap_num=0; IW8X_MIC_CAPTURE=1 -> cap_num=2; SIL_MIC_CAPTURE=0 forces 0)
out_rep0=$(SIL_REFLEX_APP=iw8x FAKE_CA="$tmp/ca_ok/winecoreaudio.so" DYLD_INSERT_LIBRARIES="$mw19_dylib" \
  "$tmp/ca_probe" 'C:\iw8x-game\game_dx12_ship_replay.exe' 2>&1)
echo "$out_rep0" | grep -Fq 'CA rc=0 cap_num=0'
out_rep1=$(SIL_REFLEX_APP=iw8x IW8X_MIC_CAPTURE=1 FAKE_CA="$tmp/ca_ok/winecoreaudio.so" DYLD_INSERT_LIBRARIES="$mw19_dylib" \
  "$tmp/ca_probe" 'C:\iw8x-game\game_dx12_ship_replay.exe' 2>&1)
echo "$out_rep1" | grep -Fq 'CA rc=0 cap_num=2'
out_rep_force0=$(SIL_REFLEX_APP=iw8x IW8X_MIC_CAPTURE=1 SIL_MIC_CAPTURE=0 FAKE_CA="$tmp/ca_ok/winecoreaudio.so" DYLD_INSERT_LIBRARIES="$mw19_dylib" \
  "$tmp/ca_probe" 'C:\iw8x-game\game_dx12_ship_replay.exe' 2>&1)
echo "$out_rep_force0" | grep -Fq 'CA rc=0 cap_num=0'
# Stays inert on IW8x.exe and iw8-mod.exe (never patches winecoreaudio -> cap_num=2 untouched)
out_iw8x=$(SIL_REFLEX_APP=iw8x FAKE_CA="$tmp/ca_ok/winecoreaudio.so" DYLD_INSERT_LIBRARIES="$mw19_dylib" \
  "$tmp/ca_probe" 'C:\Program Files\IW8x\IW8x.exe' 2>&1)
echo "$out_iw8x" | grep -Fq 'CA rc=0 cap_num=2'
out_iw8m=$(SIL_REFLEX_APP=iw8mod FAKE_CA="$tmp/ca_ok/winecoreaudio.so" DYLD_INSERT_LIBRARIES="$mw19_dylib" \
  "$tmp/ca_probe" 'C:\iw8mod\iw8-mod.exe' 2>&1)
echo "$out_iw8m" | grep -Fq 'CA rc=0 cap_num=2'
echo "PASS 5: libmw19-crossarch-arm64.dylib activates on game_dx12_ship_replay.exe and stays inert on IW8x.exe & iw8-mod.exe"

# 6. Stop restores display mode BEFORE stopping wineserver
ord="$tmp/stop-order"
: > "$ord"
cat > "$tmp/fake-dm" <<SH
#!/bin/bash
printf 'dm:%s\n' "\$*" >> "$ord"
SH
cat > "$eng/bin/wineserver" <<SH
#!/bin/bash
printf 'ws:%s\n' "\$*" >> "$ord"
SH
chmod 755 "$tmp/fake-dm" "$eng/bin/wineserver"
env HOME="$f_home" SIL_HOME="$sil" SIL_DISPLAYMODE_BIN="$tmp/fake-dm" SIL_GAMEPOLICYCTL_BIN=/nonexistent \
  "$test_kit/iw8x.sh" stop
dm_ln=$(grep -n '^dm:restore$' "$ord" | head -n1 | cut -d: -f1)
ws_ln=$(grep -n '^ws:-k$' "$ord" | head -n1 | cut -d: -f1)
test -n "$dm_ln" && test -n "$ws_ln" && test "$dm_ln" -lt "$ws_ln"
echo "PASS 6: IW8x stop restores display mode before stopping wineserver"

# 7. Native seta profile tuner: strips legacy setcl, enforces mandatory guards & adv_options.ini every launch,
#    writes hardware defaults once while preserving subsequent player edits, and stays symlink-safe.
players_dir="$sil/prefix-iw8x-crossarch/drive_c/users/crossover/Documents/Call of Duty Modern Warfare/players"
rm -f "$players_dir/.sil-iw8x-ca-hw" "$players_dir/.sil-iw8x-ca-hw.profiles"
cat > "$players_dir/config.cfg" <<'CFG'
// generated by Infinity Ward, do not modify
setcl 895653276 "1920x1080"
setcl -1492172900 "Fullscreen borderless window"
// generated by Infinity Ward, do not modify
seta r_allowHDR "1"
seta r_tessellation "2_Near"
seta r_dxrEnabledMenuOption "1"
seta r_vrsEnabled "1"
seta r_ssrMode "High"
seta com_cinematicGPUDecoding "1"
seta cl_framerate_limit_enabled "0"
seta cl_menu_framerate_limit "250"
seta cl_out_of_focus_framerate_limit "30"
seta cl_ingame_framerate_limit "250"
seta r_refreshRate "50.000"
seta r_sceneResolutionMultiplier "66"
seta r_sceneResolutionMultiplierTarget "66"
seta r_shadowTileResolution "Extra"
seta r_texFilter "TEXTURE_FILTER_ANISO2X"
seta r_postAA "None"
seta cg_autoSkipSplashScreen "0"
seta intro "1"
seta com_targetWidescreenHorzFov "80"
seta r_preloadShadersFrontendShared "1"
CFG
cat > "$players_dir/adv_options.ini" <<'INI'
// generated by Infinity Ward
version = 1
VideoMemoryScale = 0.50
RendererWorkerCount = 6
ConfigCloudStorageEnabled = 0
// generated by Infinity Ward
version = 1
VideoMemoryScale = 0.85
RendererWorkerCount = 6
ConfigCloudStorageEnabled = 1
INI
printf 'original-outside\n' > "$tmp/outside.cfg"
ln -s "$tmp/outside.cfg" "$players_dir/config-sym.cfg"

# Restore mock wine + wineserver after PASS 6
cat > "$eng/bin/wineserver" <<'WS'
#!/bin/bash
printf 'ws:%s\n' "$*" >> "$IW8X_TEST_LOG"
exit 0
WS
chmod 755 "$eng/bin/wineserver"

IW8X_VRAM_SCALE=0.50 IW8X_WORKERS=6 run_iw8x launch >"$tmp/launch-seta1.out"
! grep -q '^setcl ' "$players_dir/config.cfg"
grep -Fxq 'seta r_allowHDR "0"' "$players_dir/config.cfg"
grep -Fxq 'seta r_tessellation "0_Off"' "$players_dir/config.cfg"
grep -Fxq 'seta r_dxrEnabledMenuOption "0"' "$players_dir/config.cfg"
grep -Fxq 'seta r_vrsEnabled "0"' "$players_dir/config.cfg"
grep -Fxq 'seta r_ssrMode "Off"' "$players_dir/config.cfg"
grep -Fxq 'seta com_cinematicGPUDecoding "0"' "$players_dir/config.cfg"
grep -Fxq 'seta cl_framerate_limit_enabled "1"' "$players_dir/config.cfg"
grep -Fxq 'seta cl_menu_framerate_limit "60"' "$players_dir/config.cfg"
grep -Fxq 'seta cl_out_of_focus_framerate_limit "5"' "$players_dir/config.cfg"
grep -Fxq 'seta r_fullscreen "Fullscreen borderless window"' "$players_dir/config.cfg"
grep -Fxq 'seta r_fullscreenPreference "2"' "$players_dir/config.cfg"
grep -Fxq 'seta r_refreshRate "60.000"' "$players_dir/config.cfg"
grep -Fxq 'seta r_vsync "0"' "$players_dir/config.cfg"
grep -Fxq 'seta cl_ingame_framerate_limit "120"' "$players_dir/config.cfg"
grep -Fxq 'seta r_texFilter "TEXTURE_FILTER_ANISO16X"' "$players_dir/config.cfg"
grep -Fxq 'seta cg_autoSkipSplashScreen "1"' "$players_dir/config.cfg"
grep -Fxq 'seta cg_viewedSplashScreen "1"' "$players_dir/config.cfg"
grep -Fxq 'seta intro "0"' "$players_dir/config.cfg"
grep -Fxq 'seta com_hasHardwareSurveyRun "1"' "$players_dir/config.cfg"
grep -Fxq 'seta com_recommendedSet "1"' "$players_dir/config.cfg"
grep -Fxq 'seta com_targetWidescreenHorzFov "95"' "$players_dir/config.cfg"
grep -Fxq 'seta r_preloadShadersFrontendShared "1"' "$players_dir/config.cfg"
[ "$(grep -c '^VideoMemoryScale = ' "$players_dir/adv_options.ini")" = "1" ]
grep -Fxq 'VideoMemoryScale = 0.50' "$players_dir/adv_options.ini"
grep -Fxq 'RendererWorkerCount = 6' "$players_dir/adv_options.ini"
grep -Fxq 'ConfigCloudStorageEnabled = 0' "$players_dir/adv_options.ini"
grep -Fxq 'original-outside' "$tmp/outside.cfg"

# Second launch: preserve player edits (FOV 108, ingame FPS 144) while re-enforcing mandatory guards & adv_options.ini!
sed -i '' 's/seta com_targetWidescreenHorzFov "95"/seta com_targetWidescreenHorzFov "108"/' "$players_dir/config.cfg"
sed -i '' 's/seta cl_ingame_framerate_limit "120"/seta cl_ingame_framerate_limit "144"/' "$players_dir/config.cfg"
sed -i '' 's/seta r_allowHDR "0"/seta r_allowHDR "1"/' "$players_dir/config.cfg"
sed -i '' 's/seta cl_menu_framerate_limit "60"/seta cl_menu_framerate_limit "240"/' "$players_dir/config.cfg"
sed -i '' 's/VideoMemoryScale = 0.50/VideoMemoryScale = 0.85/' "$players_dir/adv_options.ini"

IW8X_VRAM_SCALE=0.50 IW8X_WORKERS=6 run_iw8x launch >"$tmp/launch-seta2.out"
grep -Fxq 'seta com_targetWidescreenHorzFov "108"' "$players_dir/config.cfg"
grep -Fxq 'seta cl_ingame_framerate_limit "144"' "$players_dir/config.cfg"
grep -Fxq 'seta r_allowHDR "0"' "$players_dir/config.cfg"
grep -Fxq 'seta cl_menu_framerate_limit "60"' "$players_dir/config.cfg"
grep -Fxq 'VideoMemoryScale = 0.50' "$players_dir/adv_options.ini"
rm -f "$players_dir/config-sym.cfg"
echo "PASS 7: Native seta profile tuner strips setcl, enforces mandatory guards + deduplicated adv_options.ini, preserves player edits, and is symlink-safe"

# 8. Desktop symlink isolation, Mac picker folders, External Drives sync + stale pruning, dosdevices h:/u: fallback, and status fields
pfx_desk="$sil/prefix-iw8x-crossarch/drive_c/users/crossover/Desktop"
test -d "$pfx_desk" && test ! -L "$pfx_desk"
test ! -e "$f_home/Desktop/Mac Home" && test ! -e "$f_home/Desktop/Downloads" && test ! -e "$f_home/Desktop/Linked Game Folder"
[ "$pfx_desk/Mac Home" -ef "$f_home" ]
[ "$pfx_desk/Downloads" -ef "$f_home/Downloads" ]
[ "$pfx_desk/Documents" -ef "$f_home/Documents" ]
[ "$pfx_desk/My Mac Desktop" -ef "$f_home/Desktop" ]
[ "$pfx_desk/Linked Game Folder" -ef "$game_dir" ]

# Test External Drives sync + stale-link pruning + regular file preservation + h:->u: fallback
ext_v1="$tmp/Volumes/MySSD"
ext_v2="$tmp/Volumes/SecondDisk"
ext_stale="$tmp/Volumes/UnpluggedDisk"
mkdir -p "$ext_v1/IW8xGame" "$ext_v2"
touch "$ext_v1/IW8xGame/game_dx12_ship_replay.exe"
mkdir -p "$pfx_desk/External Drives"
ln -s "$ext_stale" "$pfx_desk/External Drives/UnpluggedDisk"
printf 'keep-me\n' > "$pfx_desk/External Drives/keep-note.txt"
ln -sfn "$ext_v1" "$sil/prefix-iw8x-crossarch/dosdevices/h:"
(
  export HOME="$f_home"
  . "$test_kit/tools/wine-folders.sh"
  sil_ext_list_mounted_external() { printf '%s\tapfs\n%s\texfat\n' "$ext_v1" "$ext_v2"; }
  sil_picker_folders "$sil/prefix-iw8x-crossarch"
)
[ "$pfx_desk/External Drives/MySSD" -ef "$ext_v1" ]
[ "$pfx_desk/External Drives/SecondDisk" -ef "$ext_v2" ]
[ ! -L "$pfx_desk/External Drives/UnpluggedDisk" ]
[ -f "$pfx_desk/External Drives/keep-note.txt" ]
[ "$sil/prefix-iw8x-crossarch/dosdevices/h:" -ef "$ext_v1" ]
[ "$sil/prefix-iw8x-crossarch/dosdevices/u:" -ef "$f_home" ]
# When 0 external volumes are mounted, stale links are pruned and empty External Drives dir is removed
rm -f "$pfx_desk/External Drives/keep-note.txt"
(
  export HOME="$f_home"
  . "$test_kit/tools/wine-folders.sh"
  sil_ext_list_mounted_external() { return 0; }
  sil_picker_folders "$sil/prefix-iw8x-crossarch"
)
[ ! -e "$pfx_desk/External Drives" ]

# Test iw8x.sh status auto-detection: LevelDB profilePaths -> dosdevices/d: -> macOS path, plus shaders_warm=0|1
ln -sfn "$ext_v1" "$sil/prefix-iw8x-crossarch/dosdevices/d:"
ldb_dir="$sil/prefix-iw8x-crossarch/drive_c/users/crossover/AppData/Local/com.IW8x.launcher/EBWebView/Default/Local Storage/leveldb"
mkdir -p "$ldb_dir"
printf 'prefix{"profilePaths":{"latest":"D:\\\\IW8xGame\\\\game_dx12_ship_replay.exe"}}suffix' > "$ldb_dir/000009.log"
fake_darwin_cache="$tmp/darwin-cache"
mkdir -p "$fake_darwin_cache"
st_cold=$(SIL_DARWIN_USER_CACHE_DIR="$fake_darwin_cache" run_iw8x status)
echo "$st_cold" | grep -Fxq "installed_game_path=$ext_v1/IW8xGame"
echo "$st_cold" | grep -Fxq "shaders_warm=0"
mkdir -p "$fake_darwin_cache/io.siliconium.iw8x.crossarch.mtl0.test/au.gare.callum.wine/com.apple.metal/16777235_530"
dd if=/dev/zero of="$fake_darwin_cache/io.siliconium.iw8x.crossarch.mtl0.test/au.gare.callum.wine/com.apple.metal/16777235_530/functions1.data" bs=1048576 count=11 2>/dev/null
st_warm=$(SIL_DARWIN_USER_CACHE_DIR="$fake_darwin_cache" run_iw8x status)
echo "$st_warm" | grep -Fxq "shaders_warm=1"
echo "PASS 8: Desktop symlink isolation, Mac picker folders, External Drives sync/pruning, h:->u: fallback, and status (LevelDB + shaders_warm)"

# 9. Deferred displaymode 1x + Game Mode (only on 3D game start, immediate restore on game exit) & external-drive stop tracking
dm_trace="$tmp/dm-trace.log"
: > "$dm_trace"
cat > "$tmp/trace-dm" <<SH
#!/bin/bash
if [ "\$1" = "current" ]; then echo "2560 1440 120"; exit 0; fi
if [ "\$1" = "plan" ]; then echo "1920 1080 120 1x"; exit 0; fi
if [ "\$1" = "info" ]; then echo "desktop_width=1920"; echo "desktop_height=1080"; echo "desktop_kind=1x"; exit 0; fi
printf 'dm:%s\n' "\$*" >> "$dm_trace"
if [ "\$1" = "1920" ]; then sleep 10; fi
SH
cat > "$tmp/trace-gpctl" <<SH
#!/bin/bash
printf 'gp:%s\n' "\$*" >> "$dm_trace"
SH
cat > "$tmp/fake_game.c" <<'EOF'
#include <unistd.h>
int main(void) { usleep(300000); return 0; }
EOF
clang -arch arm64 -O2 -mmacosx-version-min=15.0 -o "$tmp/fake_game" "$tmp/fake_game.c"
codesign -fs - "$tmp/fake_game" >/dev/null 2>&1
chmod 755 "$tmp/trace-dm" "$tmp/trace-gpctl"

# 9a. Launcher-only session: displaymode hold & gamemode on MUST NOT fire!
: > "$dm_trace"
env HOME="$f_home" SIL_HOME="$sil" SIL_TEST_MODE=1 \
  IW8X_ARCH=arm64 IW8X_MACOS_VERSION=27.3 IW8X_OS_BUILD=26C62 \
  IW8X_DISPLAY_MODE=1 SIL_DISPLAYMODE_BIN="$tmp/trace-dm" SIL_GAMEPOLICYCTL_BIN="$tmp/trace-gpctl" \
  "$test_kit/iw8x.sh" launch >"$tmp/launch-deferred0.out"
! grep -q '^dm:1920 1080 ' "$dm_trace"
! grep -q '^gp:game-mode set on$' "$dm_trace"

# 9b. Launcher spawns D:\ExternalGames\IW8x\game_dx12_ship_replay.exe (cwd=/tmp): displaymode + gamemode activate on game start and restore on game exit!
: > "$dm_trace"
env HOME="$f_home" SIL_HOME="$sil" SIL_TEST_MODE=1 \
  IW8X_ARCH=arm64 IW8X_MACOS_VERSION=27.3 IW8X_OS_BUILD=26C62 \
  IW8X_DISPLAY_MODE=1 SIL_DISPLAYMODE_BIN="$tmp/trace-dm" SIL_GAMEPOLICYCTL_BIN="$tmp/trace-gpctl" \
  IW8X_TEST_SPAWN_GAME_BIN="$tmp/fake_game" \
  "$test_kit/iw8x.sh" launch >"$tmp/launch-deferred1.out"
grep -q '^dm:1920 1080 ' "$dm_trace"
grep -Fxq 'gp:game-mode set on' "$dm_trace"
grep -Fxq 'dm:restore' "$dm_trace"
grep -Fxq 'gp:game-mode set auto' "$dm_trace"

# 9c. External-drive lingering game process is terminated by iw8x.sh stop
cat > "$tmp/fake_game_long.c" <<'EOF'
#include <unistd.h>
int main(void) { sleep(30); return 0; }
EOF
clang -arch arm64 -O2 -mmacosx-version-min=15.0 -o "$tmp/fake_game_long" "$tmp/fake_game_long.c"
codesign -fs - "$tmp/fake_game_long" >/dev/null 2>&1
(
  cd /tmp
  export WINEPREFIX="$sil/prefix-iw8x-crossarch"
  exec -a 'D:\ExternalGames\IW8x\game_dx12_ship_replay.exe' "$tmp/fake_game_long"
) &
lingering_pid=$!
sleep 0.1
kill -0 "$lingering_pid" 2>/dev/null
env HOME="$f_home" SIL_HOME="$sil" SIL_TEST_MODE=1 SIL_DISPLAYMODE_BIN="$tmp/fake-dm" SIL_GAMEPOLICYCTL_BIN=/nonexistent \
  "$test_kit/iw8x.sh" stop
sleep 0.1
if kill -0 "$lingering_pid" 2>/dev/null; then
  kill -KILL "$lingering_pid" 2>/dev/null || true
  echo "FAIL: iw8x.sh stop did not terminate external-drive game_dx12_ship_replay.exe" >&2
  exit 1
fi
echo "PASS 9: Deferred displaymode/Game Mode (launcher-safe, game-triggered, immediate restore) and external-drive stop tracking"

# 10. Uninstall iw8x cleans prefix, engine, cache, logs, and IW8X_* settings while preserving game folder
printf 'IW8X_DIR=%s\nIW8X_HUD=1\nKEEP_ME=1\n' "$game_dir" > "$sil/settings.conf"
printf 'keep-game\n' > "$game_dir/game_dx12_ship_replay.exe"
env HOME="$f_home" SIL_HOME="$sil" SIL_TEST_MODE=1 "$test_kit/uninstall.sh" iw8x >/dev/null
test ! -e "$sil/prefix-iw8x-crossarch"
test ! -e "$sil/cache/iw8x-crossarch-engine"
test ! -e "$sil/cache/iw8x-crossarch"
test ! -e "$sil/logs/iw8x"
test ! -e "$sil/logs/iw8x.log"
test ! -e "$sil/logs/iw8x-install.log"
! grep -q '^IW8X_' "$sil/settings.conf"
grep -Fxq 'KEEP_ME=1' "$sil/settings.conf"
test -f "$game_dir/game_dx12_ship_replay.exe"
grep -Fq 'SIL_IW8X_WV2_TIMEOUT_SEC:-600' "$kit/iw8x.sh"
grep -Fq 'Downloading Microsoft Edge WebView2 Runtime" 295' "$kit/iw8x.sh"
grep -Fq 'ole32.dll!RevokeDragDrop' "$kit/tools/mw19-crossarch-nop.c"
echo "PASS 10: uninstall.sh iw8x cleans IW8x runtime/settings and preserves game folder"

echo "ALL IW8X TESTS PASSED"
