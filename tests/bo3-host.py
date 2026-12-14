"""Exercise both BO3 host tool slices against a disposable x86_64 child."""
from pathlib import Path
from statistics import median
import shutil
import subprocess
import sys
import tempfile
import time

root = Path(__file__).resolve().parents[1]
bundle = Path(sys.argv[1]).resolve()
subprocess.run(["shasum", "-a", "256", "-c", "SHA256SUMS"], cwd=bundle, check=True)
with tempfile.TemporaryDirectory() as base:
    temp = Path(base).resolve() / "Game folder"
    folder = temp / "CoDBlkOps3.app/Contents/MacOS"
    folder.mkdir(parents=True)
    tools = temp / "BO3MacFix"
    tools.mkdir()
    for tool in ("AppBundleExe", "Install_BO3MacFix"):
        shutil.copy2(bundle / tool, tools / tool)
        subprocess.run(["lipo", str(bundle / tool), "-thin", "x86_64", "-o", str(temp / tool)], check=True)
        assert (temp / tool).read_bytes() == (root / "kit/payload/bo3/1 - Install/BO3MacFix" / tool).read_bytes()
    # The child only checks synthetic parameters. No game components are loaded.
    subprocess.run(["clang", "-arch", "x86_64", "-dynamiclib", "-x", "c", "-", "-o", str(tools / "BO3MacFix.dylib")],
                   input=b"int dummy;", check=True)
    subprocess.run(["clang", "-arch", "x86_64", "-x", "c", "-", "-o", str(folder / "CoDBlkOps3_Exe")],
                   check=True, input=b'''
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
int main(int n, char **a) {
    if (n != 2 || strcmp(a[1], "pass through") ||
        strcmp(getenv("SteamAppId"), "311210") ||
        strcmp(getenv("BO3MACFIX_PLAYERNAME"), "Test player") ||
        strcmp(getenv("BO3MACFIX_FRIENDSONLY"), "true") ||
        strcmp(getenv("BO3MACFIX_WINEPATH"), "Sample Path") ||
        !strstr(getenv("WINEPREFIX"), "BO3MacFix/pfx") ||
        access("CoDBlkOps3_Exe", X_OK)) return 8;
    return 37;
}''')
    samples = {"x86_64": [], "arm64": []}
    launcher = folder / "AppBundleExe"
    backup = folder / "AppBundleExe_backup"
    for arch in samples:
        launcher.write_bytes(b"original")
        subprocess.run(["/usr/bin/arch", "-" + arch, str(tools / "Install_BO3MacFix")],
                       cwd=tools, input=b"1\n\n\n0\n", timeout=10, check=True, stdout=subprocess.DEVNULL)
        assert launcher.read_bytes() == (tools / "AppBundleExe").read_bytes()
        assert backup.read_bytes() == b"original"
        launcher.unlink()
        backup.unlink()
    shutil.copy2(tools / "AppBundleExe", launcher)
    for i in range(6):
        for arch in list(samples)[::(-1 if i % 2 else 1)]:
            t = time.monotonic()
            run = subprocess.run(["/usr/bin/arch", "-" + arch, str(launcher), "--playername", "Test player",
                                  "--winepath", "Sample Path", "--friendsonly", "pass through"],
                                 cwd=temp, timeout=10, env={"HOME": str(temp), "PATH": "/usr/bin:/bin"},
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            elapsed = round((time.monotonic() - t) * 1000, 2)
            assert run.returncode == 37, (run.returncode, run.stderr[:200])
            if i:
                samples[arch].append(elapsed)
    for arch, values in samples.items():
        print(arch, "ms", values, "median", median(values))
    print("PASS both installers, backup, launcher options, working directory and child status")
