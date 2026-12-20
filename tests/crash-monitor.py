#!/usr/bin/env python3
"""macOS integration tests. All signals target disposable test processes only."""
import os
from pathlib import Path
import re
import resource
import select
import signal
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
MONITOR = (Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else
           ROOT / 'dist/Siliconium.app/Contents/Helpers/SiliconiumCrashMonitor')
if not os.access(MONITOR, os.X_OK):
    raise SystemExit(f'Cannot run {MONITOR}. Build with ./build-app.sh or pass a monitor executable.')
CATALOG = (ROOT / 'app/Sources/Siliconium/GameCatalog.swift').read_text()
IMAGES = ' '.join(exe.rsplit('/', 1)[-1].rsplit('\\', 1)[-1]
                  for exe in re.findall(r'exe: "([^"]+)"', CATALOG))
FAULT = ('wine: Unhandled page fault on write access to 0000000000000000 '
         'at address 00000001400029DB (thread 018c), starting debugger...\n')
ATTACH = 'WineDbg attached to pid 0188\n'
USAGE = 'Usage:\n\twinedbg [ [ --gdb ] [ <prog-name> [ <prog-args> ] | <num> | <file.mdmp> | --help ]\n'


def dump(exe):
    return (FAULT + ATTACH + '=>0 0x000001400029db in ntdll (+0x29db) (0x00000000)\n'
            '  1 0x000001400029db in PRIVATE (+0x29db) (0x00000000)\n'
            '00000188 (D) Z:\\Users\\PRIVATE\\' + exe + '\n')


def wait_for(check, message):
    end = time.monotonic() + 5
    while not check():
        if time.monotonic() > end:
            raise AssertionError(message)
        time.sleep(.02)


def start(logs):
    p = subprocess.Popen([MONITOR, str(os.getpid()), logs, 'test'],
                         env={'SIL_GAME_IMAGES': IMAGES}, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    assert select.select([p.stdout], [], [], 8)[0], 'monitor startup timed out'
    assert p.stdout.readline() == b'Ready\n' and logs.is_dir(), 'monitor did not attach'
    assert p.poll() is None, p.returncode
    return p


def reports(logs):
    return list(logs.glob('Crash-*.log'))


def check(logs, count, text=None):
    if count:
        wait_for(lambda: len(reports(logs)) >= count, f'missing report {count}')
    time.sleep(.1)
    files = reports(logs)
    assert len(files) == count, files
    if text:
        assert any(text in path.read_text() for path in files), text
    for path in files:
        assert path.stat().st_mode & 0o077 == 0
        data = path.read_text()
        assert not any(token in data for token in ['PRIVATE', '/Users/', 'Z:\\', '12345678901234567'])


def append(path, data):
    with path.open('a') as f:
        f.write(data)


def test_streams(root):
    logs = root / 'logs'
    logs.mkdir()
    game = logs / 'own-wwii-sp.log'
    game.write_text(dump('s2_sp64_ship.exe'))
    (logs / 'mw19').mkdir()
    (logs / 'mw19/20261211T123456-123.log').write_text(dump('ModernWarfare.exe'))
    p = start(logs)
    try:
        append(game, '--- launch\nerr:seh:raise_exception c0000005\nERROR: launcher exited with code 5\n'
               'err:module:import_dll DLL missing\nSegmentation fault: 11\n' + FAULT + ATTACH)
        (logs / 'steam.log').write_text(dump('steamwebhelper.exe') + FAULT + ATTACH + USAGE)
        (logs / 'setup.log').write_text(dump('CoDSP.exe'))
        (logs / 'battlenet.log').write_text(dump('Battle.net.exe'))
        append(game, '--- switch\n' + dump('boiii-launcher.exe') +
               dump('CoDSP.exe').replace('00000188 (D)', '00000181 (D)'))
        append(game, 'wine: Unhandled exception 0xc000013a at address 01234 (thread 018c)\n'
               + ATTACH + '00000188 (D) CoDSP.exe\n')
        time.sleep(.3)
        check(logs, 0)
        append(game, '--- launch\nWWII mode=sp\nWWII build-476600=123\nWWII mode=PRIVATE\n'
               'WWII build-476620=12345678901234567\n' + FAULT[:41])
        time.sleep(.1)
        append(game, dump('s2_sp64_ship.exe')[41:])
        check(logs, 1, 'WWII build-476600=123')
        assert 'Frame: ntdll+0x29db' in reports(logs)[0].read_text()
        append(logs / 'steam.log', dump('BlackOps3.exe'))
        check(logs, 2, 'Process: blackops3.exe')
        game.write_text('--- now (older lines removed: Siliconium keeps the newest 1 MB of this log)\n'
                        '--- old launch\n' + dump('s2_sp64_ship.exe') +
                        '\n--- End of retained Siliconium log ---\n')
        check(logs, 2)
        append(game, '--- next launch\n' + dump('s2_sp64_ship.exe'))
        check(logs, 3)
        short = logs / 'own-cod1-sp.log'
        short.write_text(FAULT + ATTACH + USAGE)
        check(logs, 4, 'Launch: own-cod1-sp')
        short.write_text(dump('CoDSP.exe') + 'padding\n' * 100)
        check(logs, 5, 'Process: codsp.exe')
        (logs / 'bo7-kronos').mkdir()
        (logs / 'bo7-kronos/20261213T123456-native-1234.log').write_text(dump('cod25-cod.exe'))
        check(logs, 6, 'Process: cod25-cod.exe')
        (logs / 'mw19/20261213T123456-123.log').write_text(dump('ModernWarfare.exe'))
        check(logs, 7, 'Process: modernwarfare.exe')
        game.unlink()
        game.write_text(dump('s2_sp64_ship.exe'))
        check(logs, 8)
        game.write_text(dump('s2_sp64_ship.exe'))
        check(logs, 9)
        assert p.poll() is None
    finally:
        p.terminate()
        p.wait()
    print('Wine sessions, attribution, privacy, rotation and restarts passed', flush=True)


def test_catalog(root):
    # Exercise the launcher's actual mode and executable combinations.
    script = (ROOT / 'kit/tools/steam-games.sh').read_text()
    modes = re.findall(r'^\s*([a-z0-9]+):(sp|mp|zm)\)\s*s_exe=([^ ]+)', script, re.M)
    assert modes
    routes = {f'steam-{game}-{part}': exe for game, part, exe in modes}
    routes.update({
        'battlenet-bo4': 'BlackOps4.exe', 'battlenet-mw2r': 'MW2CR.exe',
        'boiii-play': 'boiii-beta.exe', 'iw7mod': 'iw7-mod.exe', 'iw4-play': 'iw4x.exe',
        'bo2-zombies': 'plutonium-bootstrapper-win32.exe', 'horizonmw': 'hmw-mod.exe',
        'own-wwii-zm': 's2_mp64_ship.exe', 'mw19/20261213T132446-123': 'ModernWarfare.exe',
        'bo7-kronos/20261213T132446-native-123': 'cod25-cod.exe',
        'iw8-linuxhost/20261213T132446-123': 'ModernWarfare.exe',
        'iw8-gptk4/20261213T132446-123': 'ModernWarfare.exe',
        'bo6/20261218T161843-crossarch-123': 'sp24-cod.exe',
        'coldwar/latest': 'BlackOpsColdWar.exe',
        'mw4/20261218T161843-crossarch-123': 'sp26-cod.exe',
    })
    logs = root / 'catalog'
    p = start(logs)
    try:
        for route, exe in routes.items():
            path = logs / (route + '.log')
            path.parent.mkdir(exist_ok=True)
            path.write_text(dump(exe))
        check(logs, len(routes))
        found = {re.search('Launch: (.+)', f.read_text())[1] for f in reports(logs)}
        assert found == {route.split('/')[0] for route in routes}
    finally:
        p.terminate()
        p.wait()
    print(f'{len(routes)} synthetic game and client launch routes passed', flush=True)


def test_native(root):
    logs = root / 'native'
    p = start(logs)
    try:
        for status in [0, 1, 5, 139, -signal.SIGTERM, -signal.SIGKILL, -signal.SIGINT, -signal.SIGABRT]:
            script = 'import os,sys,signal; signal.signal(signal.SIGINT,signal.SIG_DFL); sys.stdin.read(1); os._exit(int(sys.argv[1]))'
            child = subprocess.Popen([sys.executable, '-c', script, str(status)], stdin=subprocess.PIPE)
            p.stdin.write(f'{child.pid} CoDSP.exe\n'.encode())
            p.stdin.flush()
            time.sleep(.12)
            if status < 0:
                child.send_signal(-status)
            else:
                child.stdin.close()
            child.wait(timeout=3)
        check(logs, 1, 'Fatal macOS signal: SIGABRT')
        assert 'Process: codsp.exe' in reports(logs)[0].read_text()
        append(logs / 'own-cod1-sp.log', dump('CoDSP.exe'))
        check(logs, 1)
        assert p.poll() is None
    finally:
        p.terminate()
        p.wait()
    print('Native signals, manual stops, numeric exits and duplicate suppression passed', flush=True)


def test_parent(root):
    for status in [0, 139, -signal.SIGTERM, -signal.SIGKILL, -signal.SIGTRAP]:
        logs = root / f'parent-{status}'
        # The monitor inherits stderr, so communicate() also waits for it to exit.
        p = subprocess.run([sys.executable, __file__, MONITOR, 'parent', logs, str(status)],
                           stderr=subprocess.PIPE, timeout=12)
        assert p.returncode == status, p.returncode
        check(logs, int(status == -signal.SIGTRAP))
        if status == -signal.SIGTRAP:
            body = reports(logs)[0].read_text()
            assert 'Process: Siliconium' in body and 'Fatal macOS signal: SIGTRAP' in body
    print('Siliconium parent crash and clean monitor shutdown passed', flush=True)


def test_crossarch_aborts(root):
    logs = root / 'crossarch'
    (logs / 'bo6').mkdir(parents=True)
    (logs / 'mw4').mkdir(parents=True)
    (logs / 'iw8-gptk4').mkdir(parents=True)
    p = start(logs)
    try:
        # Preventative interposer messages mentioning MTLCompilerService crashes must NOT create reports.
        iw8 = logs / 'iw8-gptk4/20261219T082940-crossarch-81854.log'
        iw8.write_text(
            '[mw19-ca] skipped D3DMStageCache::CompileHull (arm64, prevents MTLCompilerService crashes)\n'
            '[mw19-d3dm] skipped D3DMStageCache::CompileHull (prevents MTLCompilerService crashes)\n'
        )
        time.sleep(.2)
        check(logs, 0)
        bo6 = logs / 'bo6/20261218T161843-crossarch-999.log'
        private_dir = '/' + 'Users/PRIVATE'
        bo6.write_text(
            '--- launch\n'
            'err:seh:raise_exception harmless\n'
            f'Assertion failed: (emulated forward to an arm pc in {private_dir}/build) '
            '(ThreadContextRegisterState.cpp:395 move_to_instruction_boundary)\n'
        )
        check(logs, 1, 'CrossArchitecture assertion (ThreadContextRegisterState.cpp:395 move_to_instruction_boundary)')
        mw4 = logs / 'mw4/20261218T161844-crossarch-998.log'
        mw4.write_text(f'MTLCompilerService crashed compiling {private_dir}/shader.air\n')
        check(logs, 2, 'MTLCompilerService fatal error')
        # Non-CrossArch log must ignore generic assertion text without writing a report.
        (logs / 'own-wwii-sp.log').write_text('Assertion failed: (x) (foo.cpp:12)\n')
        time.sleep(.2)
        check(logs, 2)
        assert p.poll() is None
    finally:
        p.terminate()
        p.wait()
    print('CrossArch and MTLCompilerService native abort parsing passed', flush=True)


if __name__ == '__main__':
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    if len(sys.argv) > 2 and sys.argv[2] == 'parent':
        monitor = start(Path(sys.argv[3]))
        status = int(sys.argv[4])
        if status < 0:
            os.kill(os.getpid(), -status)
        os._exit(status)
    with tempfile.TemporaryDirectory() as tmp:
        test_streams(Path(tmp))
        test_catalog(Path(tmp))
        test_native(Path(tmp))
        test_crossarch_aborts(Path(tmp))
        test_parent(Path(tmp))
