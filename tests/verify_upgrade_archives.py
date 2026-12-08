"""Exercise the released RC4 manager against a complete, newly built Windows archive."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

RC4_SHA256 = '5226237648bb39cf72b4f53238d800c278f750e388b7ba98a85d64f459afb5e1'


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify(old_archive, candidate, powershell, live):
    if sha(old_archive) != RC4_SHA256:
        raise ValueError('The reference manager does not match the official RC4 archive')
    with tempfile.TemporaryDirectory(prefix='tsa-', dir=os.environ.get('RUNNER_TEMP')) as scratch:
        root = Path(scratch)
        manager = root / 'original manager'
        game = root / 'game with spaces'
        with zipfile.ZipFile(old_archive) as old:
            old.extractall(manager)
            previous = json.loads(old.read('manifest.json'))['package']
        with zipfile.ZipFile(candidate) as new:
            metadata = json.loads(new.read('manifest.json'))
            version, package = metadata['version'], metadata['package']
            expected = new.read(package)
        client = metadata['client_versions'][0]
        active = game / 'mods' / client
        active.mkdir(parents=True)
        (game / 'Tanki.exe').write_bytes(b'fixture')
        shutil.copyfile(manager / previous, active / previous)
        unrelated = active / 'another-mod.mtmod'
        unrelated.write_bytes(b'other mod')
        data = game / 'mods/configs/tanksession_analytics'
        (data / 'profiles').mkdir(parents=True)
        samples = {'battles.jsonl': b'{"synthetic":true}\n',
                   'battles.jsonl.pending.jsonl': b'{"pending":true}\n',
                   'settings.json': b'{"experimental_gameface_ui":true}',
                   'profiles/' + 'a' * 64 + '.json': b'{"version":2,"goals":[]}'}
        for name, contents in samples.items():
            (data / name).write_bytes(contents)
        checksum = candidate.with_suffix(candidate.suffix + '.sha256')
        release = {'tag_name': 'v' + version, 'draft': False, 'prerelease': '-' in version, 'assets': []}
        for path in (candidate, checksum):
            release['assets'].append({'name': path.name, 'size': path.stat().st_size, 'state': 'uploaded',
                                      'browser_download_url': 'https://github.com/xeemoff/tanksession-analytics/releases/download/v' + version + '/' + path.name,
                                      'digest': 'sha256:' + sha(path)})
        descriptor = root / 'release.json'
        descriptor.write_text(json.dumps(release), encoding='utf-8')
        env = dict(os.environ, TSA_OLD=str(manager), TSA_GAME=str(game), TSA_CLIENT=client, TSA_VERSION=version,
                   TSA_RELEASE=str(descriptor), TSA_ZIP=str(candidate), TSA_SUM=str(checksum))
        script = """
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
. (Join-Path $env:TSA_OLD 'Manage-TankSession.ps1')
"""
        if not live:
            # Only release transport is substituted before the candidate is public.
            script += """
function Get-TankSessionReleaseJson {
    param($Suffix, $Progress)
    if ($Suffix -ne '?per_page=100' -and $Suffix -ne ('/tags/v' + $env:TSA_VERSION)) { throw 'Unexpected endpoint' }
    Get-Content -LiteralPath $env:TSA_RELEASE -Raw | ConvertFrom-Json
}
function Receive-TankSessionFile {
    param($Url, $Destination, $Limit, $Progress, $Stage, $Api)
    $file = if ($Url.EndsWith('.sha256')) { $env:TSA_SUM } else { $env:TSA_ZIP }
    [IO.File]::Copy($file, $Destination)
}
"""
        script += """
$currentVersion = (Read-TankSessionBundle $env:TSA_OLD).version
$offer = Get-TankSessionUpdate $currentVersion $true
if ($offer.Available -cne $env:TSA_VERSION) { throw ('Unexpected update offer: ' + $offer.Available) }
$result = Install-TankSessionUpdate $env:TSA_OLD $env:TSA_OLD $env:TSA_GAME $env:TSA_CLIENT $offer.Available $true
$current = Read-TankSessionManagerPointer $env:TSA_OLD
@{ installed = $result; current = $current } | ConvertTo-Json -Depth 4 -Compress
"""
        result = subprocess.run([str(powershell), '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
                                 '-Command', script], env=env, capture_output=True, text=True, encoding='utf-8', timeout=180)
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        report = json.loads(result.stdout)
        update = report['installed']
        assert update['Status'] == 'updated' and report['current']['Version'] == version
        assert Path(report['current']['Directory']).samefile(update['Directory'])
        assert (active / package).read_bytes() == expected and not (active / previous).exists()
        assert (Path(update['Backup']) / previous).read_bytes() == (manager / previous).read_bytes()
        assert unrelated.read_bytes() == b'other mod'
        with zipfile.ZipFile(update['HistoryBackup']) as history:
            for name, contents in samples.items():
                assert (data / name).read_bytes() == contents
                if name != 'battles.jsonl.pending.jsonl':
                    assert history.read(name) == contents
        if os.name == 'nt':
            env['LOCALAPPDATA'] = str(root / 'user preferences')
            launch = subprocess.run([os.environ['COMSPEC'], '/d', '/c', 'manager.cmd', '-SmokeTest'],
                                    cwd=manager, env=env, stdin=subprocess.DEVNULL, capture_output=True,
                                    text=True, encoding='utf-8', timeout=60)
            if launch.returncode:
                raise RuntimeError(launch.stdout + launch.stderr)
            form = json.loads(launch.stdout)
            assert form['Status'] == 'constructed' and form['Version'] == version
            assert Path(form['ManagerRoot']).samefile(manager)
        print('RC4 ->', version, 'passed. Checked package, manager pointer, backups, original data and unrelated mod.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('old_archive', type=Path)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('--powershell', default='powershell.exe')
    parser.add_argument('--live', action='store_true', help='use production GitHub release transport')
    args = parser.parse_args()
    verify(args.old_archive.resolve(), args.candidate.resolve(), args.powershell, args.live)
