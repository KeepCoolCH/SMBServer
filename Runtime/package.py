from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import shutil
import subprocess
import sys

build = Path(sys.argv[1]).resolve() / 'bin'
output = Path(sys.argv[2]).resolve()
identity = sys.argv[3]
ports = Path(sys.argv[4]).resolve()
programs = ['smbd', 'smbpasswd', 'samba-dcerpcd', 'rpcd_classic', 'rpcd_lsad', 'rpcd_winreg']
modules = ['modules/vfs/fruit.dylib', 'modules/vfs/streams_xattr.dylib']
libraries = {p.name: p for p in (build/'shared').rglob('*.dylib')}
sources = {name: build/name for name in programs + modules}
commands = {}

def read_commands(items):
    paths = {str(path): name for name, path in items.items()}
    listing = subprocess.check_output(['otool', '-l', *paths], text=True)
    for line in listing.splitlines():
        if line.endswith(':') and line[:-1] in paths:
            name = paths[line[:-1]]
            commands[name] = []
            kind = None
        elif line.strip().startswith('cmd '):
            kind = line.split()[1]
        elif line.strip().startswith(('path ', 'name ')) and kind:
            value = line.strip().split(' ', 1)[1].split(' (offset')[0]
            if kind == 'LC_RPATH':
                commands[name].extend(['-delete_rpath', value])
            elif kind == 'LC_ID_DYLIB':
                commands[name].extend(['-id', '@rpath/' + Path(name).name])
            elif 'DYLIB' in kind and not value.startswith(('/usr/lib/', '/System/Library/')):
                dep = Path(value).name
                source = libraries[dep] if value.startswith('@rpath/') else Path(value)
                if value.startswith('/opt/local/'):
                    source = ports / value.lstrip('/')
                if not source.is_file():
                    raise ValueError(value)
                sources.setdefault(dep, source)
                if value != '@rpath/' + dep:
                    commands[name].extend(['-change', value, '@rpath/' + dep])

while len(commands) < len(sources):
    remaining = {name:path for name,path in sources.items() if name not in commands}
    read_commands(remaining)
    if not remaining.keys() <= commands.keys():
        raise ValueError(remaining.keys() - commands.keys())

def package(name):
    info = subprocess.check_output(['vtool', '-show-build', sources[name]], text=True)
    versions = [line.split()[1] for line in info.splitlines() if line.strip().startswith('minos ')]
    if not versions or any(tuple(map(int, v.split('.'))) > (14, 6, 0) for v in versions):
        raise ValueError(f'{name} requires macOS {versions}')
    target = output/name
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(sources[name], target)
    target.chmod(0o755)
    args = commands[name]
    if name in programs:
        args.extend(['-add_rpath', '@executable_path'])
    if args:
        subprocess.run(['install_name_tool', *args, target], check=True)
    signing = ['codesign', '--force', '--timestamp=none', '--sign', identity]
    if name in programs:
        signing.extend(['--options', 'runtime'])
    subprocess.run([*signing, target], check=True)

with ThreadPoolExecutor(6) as pool:
    list(pool.map(package, sources))
print('Packaged', len(sources), 'files')
