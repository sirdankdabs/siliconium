"""Select a session rate for CoD/UO without overwriting an archived preference."""
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

RATE = re.compile(rb'(?im)^[ \t]*seta?[ \t]+s_khz[ \t]+"?(\d+)"?[ \t]*(?://[^\r\n]*)?(?:\r?\n|$)')


def choose(cfg, command):
    if cfg.is_symlink():
        return
    data = cfg.read_bytes() if cfg.is_file() else b''
    rates = list(RATE.finditer(data))
    # Never override a player's lower rate, unusual value or ambiguous config.
    if len(rates) != len(re.findall(rb'(?im)^[ \t]*set\w*[ \t]+s_khz\b', data)):
        return
    if rates and (len(rates) != 1 or rates[0][1] != b'44'):
        return
    # Wine services can inherit pipes. A file lets us bound the wait to the
    # probe itself, even when a newly started service outlives the game.
    with tempfile.TemporaryFile() as output:
        try:
            status = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=output,
                                    stderr=subprocess.DEVNULL, timeout=8).returncode
        except (OSError, subprocess.TimeoutExpired):
            print('Miles audio probe unavailable. Keeping game settings.', file=sys.stderr)
            return
        output.seek(0)
        results = re.findall(rb'^waveOutOpen\((\d+)\)=(\d+)\r?$', output.read(4096), re.M)
    print('Miles WinMM stereo PCM16 ' + ', '.join(
        f'{int(rate)} Hz result {int(code)}' for rate, code in results), file=sys.stderr)
    if (status == 22 and [int(rate) for rate, _ in results] == [44100, 44100, 22050, 44100]
            and [int(code) == 0 for _, code in results] == [False, False, True, False]):
        # The game may archive a command-line +set. Remember just this line.
        print(rates[0][0].hex() if rates else 'absent')


def restore(cfg, prior):
    if not cfg.is_file() or cfg.is_symlink():
        return
    data = cfg.read_bytes()
    rates = list(RATE.finditer(data))
    if len(rates) != 1 or rates[0][1] != b'22':
        return
    original = b'' if prior == 'absent' else bytes.fromhex(prior)
    if original and not original.endswith(b'\n') and rates[0].end() < len(data):
        original += b'\r\n'
    with tempfile.NamedTemporaryFile(dir=cfg.parent, delete=False) as tmp:
        name = Path(tmp.name)
        try:
            tmp.write(data[:rates[0].start()] + original + data[rates[0].end():])
            tmp.close()
            name.chmod(cfg.stat().st_mode & 0o777)
            if cfg.read_bytes() == data:
                os.replace(name, cfg)
        finally:
            name.unlink(missing_ok=True)


if __name__ == '__main__':
    try:
        if sys.argv[1] == 'restore':
            restore(Path(sys.argv[2]), sys.argv[3])
        else:
            choose(Path(sys.argv[2]), sys.argv[3:])
    except OSError:
        print('Miles audio configuration inaccessible. Leaving it unchanged.', file=sys.stderr)
