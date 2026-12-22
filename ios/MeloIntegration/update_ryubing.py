"""Moves the app to another Ryubing commit. Local only: it never pushes or starts a build.

  python update_ryubing.py start [commit]   fetch Ryubing (default: its latest commit), merge it with
                                            MeloNX and apply ryubing-port.patch in ios/build/port
  python update_ryubing.py save             after fixing any conflicts in ios/build/port: write
                                            ryubing-port.patch and the new pins in prepare.py
  python update_ryubing.py pins             create the local source snapshot branch that CI reads

See "Updating Ryubing" in README.md for the whole routine.
"""
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys

import prepare

# Ryubing/Canary.git on the same host holds only a README and the release downloads.
UPSTREAM = 'https://git.ryujinx.app/projects/Ryubing.git'
BUILD = prepare.ROOT / 'ios/build'
PORT = BUILD / 'port'
STATE = BUILD / 'port-state.txt'
IDENTITY = ['-c', 'user.name=ryu', '-c', 'user.email=ryu@localhost', '-c', 'core.autocrlf=false']


def cache(*args, **kw):
    return subprocess.run(['git', '--git-dir=' + str(prepare.GIT), *args], check=True, capture_output=True, **kw).stdout.decode().strip()


def port(*args, check=True, **kw):
    return subprocess.run(['git', *IDENTITY, *args], cwd=PORT, check=check, capture_output=True, **kw)


def port_patch():
    port('add', '-A', '--intent-to-add')
    return port('diff', '--binary', '--full-index', '--no-color', '--no-ext-diff', 'HEAD').stdout


def start(commit):
    if PORT.exists():
        saved = prepare.PORT_PATCH.read_bytes().replace(b'\r\n', b'\n')
        if port_patch().replace(b'\r\n', b'\n') != saved:
            sys.exit('ios/build/port holds changes that are not in ryubing-port.patch. Run "save" first, or move the folder away.')
    cache('fetch', '--no-tags', UPSTREAM, commit)
    ryu = cache('rev-parse', 'FETCH_HEAD^{commit}')
    if prepare.git('merge-base', prepare.MELO, ryu, check=False).stdout.decode().strip() != prepare.BASE:
        sys.exit('The common ancestor changed; review BASE in prepare.py.')
    merge = prepare.git('merge-tree', '--write-tree', '--messages', '-X', 'theirs', prepare.MELO, ryu, check=False)
    if merge.returncode not in (0, 1):
        sys.exit(merge.stderr.decode())
    merged = merge.stdout.decode().splitlines()[0]
    if PORT.exists():
        # Git keeps its objects read-only, which stops Windows from deleting them.
        shutil.rmtree(PORT, onexc=lambda f, p, _: (os.chmod(p, stat.S_IWRITE), f(p)))
    prepare.extract_merge(PORT, merged, prepare.BASE, ryu)
    port('init', '-q')
    port('add', '-A', '-f')
    port('commit', '-q', '-m', 'Automatic merge')
    # The patch names files of the previous merge. The cache has them, which lets git merge changed files.
    (PORT / '.git/objects/info/alternates').write_text((prepare.GIT / 'objects').as_posix() + '\n', newline='\n')
    applied = port('apply', '--3way', '--whitespace=nowarn', '-', input=prepare.PORT_PATCH.read_bytes(), check=False)
    port('reset', '-q')
    STATE.write_text(f'{ryu} {merged}\n')
    print(cache('log', '-1', '--format=Ryubing %h, %cs: %s', ryu))
    print(cache('log', '--format=  %h %s', f'{prepare.RYU}..{ryu}') or '  no new commits')
    if applied.returncode:
        print('\nThese need a decision by hand in ios/build/port:')
        print('\n'.join(line for line in applied.stderr.decode().splitlines()
                        if 'conflict' in line.lower() or line.startswith(('error', 'U '))))
    else:
        print('\nryubing-port.patch applied without conflicts. Compile, then run "save".')


def save():
    ryu, merged = STATE.read_text().split()
    marked = port('grep', '-lE', '^(<<<<<<<|>>>>>>>) ', check=False).stdout.decode().split('\n')
    if any(name.endswith('.cs') for name in marked):
        sys.exit('Unresolved conflicts: ' + ' '.join(marked))
    prepare.PORT_PATCH.write_bytes(port_patch())
    version = re.search(r'(\d+\.\d+\.\d+)', sys.argv[2]) if len(sys.argv) > 2 else None
    path = prepare.HERE / 'prepare.py'
    text = path.read_text(encoding='utf-8')
    values = dict(RYU=ryu, RYU_TREE=cache('rev-parse', ryu + '^{tree}'), MERGED_TREE=merged)
    if version:
        values['RYU_VERSION'] = version[1]
    for name, value in values.items():
        text, count = re.subn(rf"^{name} = '[^']*'", f"{name} = '{value}'", text, flags=re.M)
        assert count == 1, name
    path.write_text(text, encoding='utf-8', newline='\n')
    print('Saved', values)
    if not version:
        print('RYU_VERSION was left alone; pass the version, for example: save 1.4.19')


def pins():
    def commit(tree, *parents):
        env = {**os.environ, **{f'GIT_{who}_{what}': value for who in ('AUTHOR', 'COMMITTER') for what, value in
               (('NAME', 'ryu'), ('EMAIL', 'ryu@localhost'), ('DATE', '2026-01-01T00:00:00Z'))}}
        return cache('commit-tree', tree, *(a for p in parents for a in ('-p', p)), '-m', 'Pinned sources', env=env)
    base = commit(prepare.BASE_TREE)
    # The tip's own tree is empty: a branch whose tip held upstream workflow files could start them.
    empty = cache('hash-object', '-t', 'tree', '-w', '--stdin', input=b'')
    tip = commit(empty, commit(prepare.MELO_TREE, base), commit(prepare.RYU_TREE, base), commit(prepare.MERGED_TREE, base))
    cache('update-ref', 'refs/heads/' + prepare.PINS_BRANCH, tip)
    print(prepare.PINS_BRANCH, tip)


if __name__ == '__main__':
    action = sys.argv[1] if len(sys.argv) > 1 else ''
    if action == 'start': start(sys.argv[2] if len(sys.argv) > 2 else 'HEAD')
    elif action == 'save': save()
    elif action == 'pins': pins()
    else: sys.exit(__doc__)
