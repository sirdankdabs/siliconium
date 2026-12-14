"""Emit bounded, non-identifying WWII context into the existing launch stream."""
import hashlib
import os
from pathlib import Path
import re
import sys


def read(path):
    try:
        with path.open('rb') as f:
            return f.read(131072).decode('utf-8', 'replace')
    except OSError:
        return ''


def setting(text, key):
    # Never forward paths, arbitrary config values, or account information.
    match = re.search(r'(?im)^[ \t]*(?:seta\s+)?"?' + re.escape(key) +
                      r'"?[ \t=]+"?(\d{1,10}(?:x\d{1,5})?|True|False)"?[ \t]*\r?$',
                      text)
    return match[1] if match else 'unknown'


def emit(key, value):
    print(f'WWII {key}={value}')


def main():
    mode, game, netstate = sys.argv[1:]
    if mode not in ('sp', 'mp', 'zm'):
        return
    root = Path(game)
    exe = 's2_sp64_ship.exe' if mode == 'sp' else 's2_mp64_ship.exe'
    emit('mode', mode)
    emit('relay', os.getenv('SIL_STEAM_RELAY') == '1')
    emit('wininet', netstate if netstate in ('native', 'builtin') else 'default')
    for app in ('476600', '476620'):
        manifest = read(root.parent.parent / ('appmanifest_' + app + '.acf'))
        emit('build-' + app, setting(manifest, 'buildid'))
    try:
        with (root / exe).open('rb') as f:
            emit('exe-bytes', os.fstat(f.fileno()).st_size)
            emit('header-sha256-prefix', hashlib.sha256(f.read(65536)).hexdigest()[:12])
    except OSError:
        emit('exe-bytes', 'unknown')
    assets = ['common.ff', 'code_post_gfx.ff', 'imagefile.toc']
    if mode != 'sp':
        assets.extend(['common_mp.ff', 'code_post_gfx_mp.ff'])
    if mode == 'zm':
        assets.extend(['common_zm_mp.ff', 'code_post_gfx_zm_mp.ff'])
    emit('missing-assets', sum(not (root / name).is_file() for name in assets))
    players = root / 'players2'
    emit('players-writable', os.access(players, os.W_OK))
    config = read(players / ('user_config.cfg' if mode == 'sp' else 'user_config_mp.cfg'))
    for label, key in [('resolution', 'r_mode'), ('preload', 'r_preloadShaders'), ('fullscreen', 'r_fullscreen')]:
        emit(label, setting(config, key))
    dxmt = os.getenv('DXMT_CONFIG', '').replace(';', '\n')
    emit('frame-latency', setting(dxmt, 'd3d11.maxFrameLatency'))
    emit('async', setting(dxmt, 'd3d11.asyncPipelineCompile'))
    cache = os.getenv('SIL_WWII_CACHE')
    if cache:
        folder = Path(cache) / exe
        emit('shader-cache', any(folder.glob('shaders_*.db')))
        emit('metal-cache', (folder / 'com.apple.metal').is_dir())


if __name__ == '__main__':
    main()
