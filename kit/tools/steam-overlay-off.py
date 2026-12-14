#!/usr/bin/env python3
"""Siliconium: turns Steam's in-game overlay off in Steam's own settings
(userdata/<account>/config/localconfig.vdf): "EnableGameOverlay" "0" for the
account and "OverlayAppEnable" "0" for each app given. The overlay does not
draw under Wine. (Removing its DLLs made Steam reinstall itself at every
start, and an unsigned stand-in made Steam refuse to start games: AppError 49,
"Corrupt file signature".) Run with Steam closed: Steam rewrites the file
when it exits.

    steam-overlay-off.py <Steam folder> <app id>...
"""
import glob
import os
import sys
import tempfile
import stat


def parse(text):
    tokens, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if c in ' \t\r\n':
            i += 1
        elif c == '/' and text.startswith('//', i):
            i = text.find('\n', i)
            i = n if i < 0 else i
        elif c in '{}':
            tokens.append(c)
            i += 1
        elif c == '"':
            j, out = i + 1, []
            while j < n and text[j] != '"':
                if text[j] == '\\' and j + 1 < n:
                    out.append(text[j:j + 2])
                    j += 2
                else:
                    out.append(text[j])
                    j += 1
            if j >= n:
                raise ValueError('unfinished string')
            tokens.append(('s', ''.join(out)))
            i = j + 1
        else:
            j = i
            while j < n and text[j] not in ' \t\r\n{}"':
                j += 1
            tokens.append(('s', text[i:j]))
            i = j
    pos = 0

    def block(nested=False):
        nonlocal pos
        items = []
        while pos < len(tokens):
            t = tokens[pos]
            if t == '}':
                if not nested:
                    raise ValueError('unexpected closing brace')
                pos += 1
                return items
            if t == '{' or pos + 1 >= len(tokens) or tokens[pos + 1] == '}':
                raise ValueError('invalid key or value')
            key = t[1]
            pos += 1
            if tokens[pos] == '{':
                pos += 1
                items.append([key, block(True)])
            else:
                items.append([key, tokens[pos][1]])
                pos += 1
        if nested:
            raise ValueError('unfinished block')
        return items

    return block()


def dump(items, depth=0):
    out = []
    tab = '\t' * depth
    for key, value in items:
        if isinstance(value, list):
            out.append(f'{tab}"{key}"\n{tab}{{\n{dump(value, depth + 1)}{tab}}}\n')
        else:
            out.append(f'{tab}"{key}"\t\t"{value}"\n')
    return ''.join(out)


def child(items, key):
    for item in items:
        if item[0].lower() == key.lower() and isinstance(item[1], list):
            return item[1]
    new = [key, []]
    items.append(new)
    return new[1]


def setval(items, key, value):
    for item in items:
        if item[0].lower() == key.lower() and not isinstance(item[1], list):
            changed = item[1] != value
            item[1] = value
            return changed
    items.append([key, value])
    return True


def update(steam, overlay_apps, configure_launch=None):
    # Steam rewrites this file on exit. Never commit a partially parsed
    # account or overwrite a replacement written while we prepared changes.
    failed = False
    for path in glob.glob(os.path.join(glob.escape(steam), 'userdata', '*', 'config', 'localconfig.vdf')):
        try:
            with open(path, encoding='utf-8', errors='surrogateescape') as f:
                original = os.fstat(f.fileno())
                data = parse(f.read())
            store = next(value for key, value in data
                         if key.lower() == 'userlocalconfigstore' and isinstance(value, list))
            changed = False
            if overlay_apps is not None:
                changed = setval(child(store, 'system'), 'EnableGameOverlay', '0')
            apps = child(child(child(child(store, 'Software'), 'Valve'), 'Steam'), 'apps')
            for app in overlay_apps or ():
                changed |= setval(child(apps, app), 'OverlayAppEnable', '0')
            if configure_launch:
                changed |= configure_launch(apps)
            if changed:
                replace_config(path, original, dump(data))
        except (OSError, ValueError, StopIteration, RecursionError):
            failed = True
    return int(failed)


def replace_config(path, original, text):
    with tempfile.NamedTemporaryFile(mode='w', dir=os.path.dirname(path), delete=False,
                                     encoding='utf-8', errors='surrogateescape') as f:
        try:
            f.write(text)
            os.fchmod(f.fileno(), stat.S_IMODE(original.st_mode))
            f.close()
            current = os.lstat(path)
            if (not os.path.samestat(current, original) or current.st_mtime_ns != original.st_mtime_ns
                    or current.st_size != original.st_size):
                raise ValueError('Steam settings changed during preparation')
            os.replace(f.name, path)
        finally:
            if os.path.exists(f.name):
                os.unlink(f.name)


if __name__ == '__main__':
    sys.exit(update(sys.argv[1], sys.argv[2:]))
