import hashlib
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile

runtime = Path(__file__).resolve().parent
identity = sys.argv[1]
env = os.environ.copy()
env.update(MACOSX_DEPLOYMENT_TARGET='14.6', PYTHONHASHSEED='1', PERL='/usr/bin/perl', PATH='/opt/local/bin:/usr/bin:/bin:/usr/sbin:/sbin',
           PYTHON='/opt/local/bin/python3.13', PKG_CONFIG='/opt/local/bin/pkg-config',
           CFLAGS='-I/opt/local/include -Wno-error -mmacosx-version-min=14.6', LDFLAGS='-L/opt/local/lib -Wl,-dead_strip_dylibs -mmacosx-version-min=14.6')

with tempfile.TemporaryDirectory() as root:
    source = Path(root) / 'samba-4.25.4'

    def fetch(url, filename, sha):
        path = Path(root) / filename
        subprocess.run(['curl', '-fLsS', url, '-o', path], check=True)
        if hashlib.sha256(path.read_bytes()).hexdigest() != sha:
            raise ValueError(filename)
        return path

    def run(*args):
        subprocess.run(args, cwd=source, env=env, check=True)

    archive = fetch('https://download.samba.org/pub/samba/stable/samba-4.25.4.tar.gz', 'samba.tar.gz',
                    '1a9e4545100e412e5404879689e07be8d9ded2b9675745984dbe115ec3e61355')
    patch = fetch('https://gitlab.com/samba-team/samba/-/commit/0da9389015101a855f4230a340165347f3f7b99c.diff', 'mac.diff',
                  '089018252c79648a6e8227b5e05c2c859a211a60f1b30b0333606256e1e7f68d')
    subprocess.run(['tar', '-xzf', archive, '-C', root], check=True)
    run('/usr/bin/patch', '-p1', '-i', patch)
    run(env['PYTHON'], runtime / 'prepare.py')
    ports = Path(root) / 'ports'
    ports.mkdir()
    for record in (runtime / 'sonoma.sha256').read_text().splitlines():
        sha, filename = record.split()
        port = filename.rsplit('-', 1)[0]
        url = f'https://fra.de.packages.macports.org/{port}/{filename}'
        package = fetch(url, filename, sha)
        run('tar', '-xf', package, '-C', ports, '--include=*dylib', '--include=*include/unicode/*')
    run('./configure', '--prefix=' + root + '/install', *shlex.split("--disable-cephfs --disable-cups --disable-iprint --disable-glusterfs --disable-python --without-acl-support --without-ad-dc --without-ads --without-ldap --without-libarchive --without-json --without-pam --without-regedit --without-syslog --without-utmp --without-winbind --with-shared-modules='!vfs_snapper' --with-system-mitkrb5 --without-gpgme"))
    cache = source / 'bin/c4che/default_cache.py'
    flags = cache.read_text()
    for flag in ['/opt/local/include', '-I/opt/local/include', '/opt/local/lib', '-L/opt/local/lib']:
        local = flag.replace('/opt/local', str(ports / 'opt/local'))
        flags = flags.replace(repr(flag), repr(local) + ', ' + repr(flag))
    cache.write_text(flags)
    run(env['PYTHON'], *shlex.split("buildtools/bin/waf build -j8 --targets=smbd/smbd,smbpasswd,samba-dcerpcd,rpcd_classic,rpcd_lsad,rpcd_winreg,vfs_fruit,vfs_streams_xattr,testparm"))
    output = Path(root) / 'Samba'
    run(env['PYTHON'], runtime / 'package.py', source, output, identity, ports)
    target = runtime / 'Samba'
    shutil.copytree(output, target, dirs_exist_ok=True)
    for old in target.rglob('*.dylib'):
        if not (output / old.relative_to(target)).exists():
            old.unlink()
