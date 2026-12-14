"""Build the Windows GUI shortcut against a private desktop and an inert manager."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest


PS = shutil.which('powershell.exe') if sys.platform == 'win32' else None
MANAGER = Path(__file__).resolve().parents[1] / 'installer' / 'Manage-TankSession.ps1'


@unittest.skipUnless(PS, 'Windows PowerShell 5.1 and Windows Shell')
class DesktopLauncherTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name) / "App folder"
        self.desktop = Path(folder.name) / 'desktop'
        self.init_manager()

    def init_manager(self):
        self.root.mkdir()
        self.desktop.mkdir(exist_ok=True)
        self.link = self.desktop / 'TankSession Analytics.lnk'
        self.exe = self.root / 'TankSession Analytics.exe'
        self.receipt = self.root / '.tanksession-launcher.sha256'
        self.batch = self.root / 'manager.cmd'
        self.batch.write_bytes(b'@exit /b 90\r\n')
        self.bootstrap = self.root / 'Start-TankSession.ps1'
        self.bootstrap.write_text("""
$report = @{
    Root = $PSScriptRoot
    WorkingDirectory = [Environment]::CurrentDirectory
    Apartment = [Threading.Thread]::CurrentThread.GetApartmentState().ToString()
    Arguments = $args.Count
}
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'startup.json'), ($report | ConvertTo-Json -Compress))
""", encoding='utf-8-sig')

    def run_ps(self, body, ok=True):
        env = dict(os.environ, TSA_COMMANDS=str(MANAGER), TSA_ROOT=str(self.root),
                   TSA_DESKTOP=str(self.desktop), TSA_LINK=str(self.link))
        script = ("$ErrorActionPreference='Stop'; . $env:TSA_COMMANDS; "
                  "[Console]::OutputEncoding=New-Object Text.UTF8Encoding $false; "
                  "try { " + body + " } catch { Write-Output $_.Exception.Message $_.InvocationInfo.PositionMessage $_.ScriptStackTrace; exit 1 }")
        result = subprocess.run([PS, '-STA', '-NoProfile', '-NonInteractive', '-ExecutionPolicy',
                                 'Bypass', '-Command', script], capture_output=True, text=True,
                                encoding='utf-8', env=env, timeout=45)
        self.assertEqual(result.returncode, 0 if ok else 1, result.stdout + result.stderr)
        return result.stdout.strip()

    def make_shortcut(self, ok=True):
        return self.run_ps('New-TankSessionDesktopShortcut $env:TSA_ROOT $env:TSA_DESKTOP', ok)

    def make_old_link(self, args=''):
        self.run_ps("$shell=New-Object -ComObject WScript.Shell; "
                    "$old=$shell.CreateShortcut($env:TSA_LINK); "
                    "$old.TargetPath=[IO.Path]::Combine($env:TSA_ROOT, 'manager.cmd'); "
                    "$old.Arguments='" + args + "'; $old.Save()")

    def test_legacy_link_migrates_to_windowed_app_and_starts_fixed_bootstrap(self):
        self.make_old_link()
        before = {p: p.read_bytes() for p in (self.batch, self.bootstrap)}
        self.assertTrue(Path(self.make_shortcut()).samefile(self.link))
        link = json.loads(self.run_ps("""
$shell=New-Object -ComObject WScript.Shell
$shortcut=$shell.CreateShortcut($env:TSA_LINK)
@{Target=$shortcut.TargetPath; Root=$shortcut.WorkingDirectory;
  Icon=$shortcut.IconLocation; Arguments=$shortcut.Arguments} | ConvertTo-Json -Compress
"""))
        self.assertTrue(Path(link['Target']).samefile(self.exe))
        self.assertTrue(Path(link['Root']).samefile(self.root))
        self.assertFalse(link['Arguments'])
        self.assertTrue(Path(link['Icon'].rsplit(',', 1)[0].strip('"')).samefile(self.exe))
        image = self.exe.read_bytes()
        self.assertEqual(hashlib.sha256(image).hexdigest(), self.receipt.read_text())
        # A Windows GUI image has subsystem 2. A console executable has subsystem 3.
        pe, = struct.unpack_from('<I', image, 0x3c)
        self.assertEqual(image[pe:pe + 4], b'PE\0\0')
        self.assertEqual(struct.unpack_from('<H', image, pe + 24 + 68)[0], 2)
        # Check the real icon resource, not just the path in the shortcut.
        self.run_ps("[IO.File]::WriteAllBytes((Join-Path $env:TSA_DESKTOP 'fixture.ico'), (Get-TankSessionIconBytes))")
        icon = (self.desktop / 'fixture.ico').read_bytes()
        length, offset = struct.unpack_from('<II', icon, 6 + 8)
        self.assertGreater(length, 0)
        self.assertIn(icon[offset:offset + length], image)
        subprocess.run([link['Target']], cwd=self.desktop, check=True, timeout=30)
        started = json.loads((self.root / 'startup.json').read_text(encoding='utf-8-sig'))
        self.assertTrue(Path(started['WorkingDirectory']).samefile(self.root))
        self.assertTrue(Path(started['Root']).samefile(self.root))
        self.assertEqual((started['Apartment'], started['Arguments']), ('STA', 0))
        self.assertTrue(Path(self.make_shortcut()).samefile(self.link))
        self.assertEqual(image, self.exe.read_bytes())
        self.assertEqual(before, {p: p.read_bytes() for p in before})

    def test_unicode_launch_and_shortcut_recreation(self):
        self.root = self.root.parent / "Мод & 'profiles' $1"
        self.desktop = self.root.parent / 'Рабочий стол'
        self.init_manager()
        self.assertTrue(Path(self.make_shortcut()).samefile(self.link))
        self.assertTrue(Path(self.make_shortcut()).samefile(self.link))
        subprocess.run([self.exe], cwd=self.desktop, check=True, timeout=30)
        started = json.loads((self.root / 'startup.json').read_text(encoding='utf-8-sig'))
        self.assertTrue(Path(started['WorkingDirectory']).samefile(self.root))
        self.assertTrue(Path(started['Root']).samefile(self.root))

    def test_shell_sees_only_committed_link_and_its_directory(self):
        self.desktop = self.root.parent / 'Рабочий стол RC9'
        self.desktop.mkdir()
        self.link = self.desktop / 'TankSession Analytics.lnk'
        report = json.loads(self.run_ps("""
$nativeSend = (Get-Command Send-TankSessionShellChange).ScriptBlock
$events = New-Object System.Collections.ArrayList
function Send-TankSessionShellChange([int]$EventId, [string]$ItemPath) {
    if (-not [IO.File]::Exists($env:TSA_LINK)) { throw 'Missing final shortcut' }
    if ([IO.Directory]::GetFiles($env:TSA_DESKTOP).Length -ne 1) { throw 'Temporary shortcut visible' }
    & $nativeSend $EventId $ItemPath
    $null = $events.Add(@{Id=$EventId; Path=$ItemPath})
}
$first = New-TankSessionDesktopShortcut $env:TSA_ROOT $env:TSA_DESKTOP
$second = New-TankSessionDesktopShortcut $env:TSA_ROOT $env:TSA_DESKTOP
@{First=$first; Second=$second; Events=$events} | ConvertTo-Json -Depth 4 -Compress
"""))
        # Windows may expand an 8.3 user profile name in the temp path.
        for key in ('First', 'Second'):
            self.assertTrue(Path(report[key]).samefile(self.link))
        events = report['Events']
        self.assertEqual([e['Id'] for e in events], [0x0002, 0x1000, 0x2000, 0x1000])
        for event, path in zip(events, (self.link, self.desktop, self.link, self.desktop)):
            self.assertTrue(Path(event['Path']).samefile(path), event)

    def test_shell_failure_keeps_committed_shortcut_and_launcher(self):
        report = json.loads(self.run_ps("""
function Send-TankSessionShellChange { throw 'Shell unavailable' }
$link = New-TankSessionDesktopShortcut $env:TSA_ROOT $env:TSA_DESKTOP -WarningVariable notices -WarningAction SilentlyContinue
@{Path=$link; Warning=$notices[0].Message} | ConvertTo-Json -Compress
"""))
        self.assertIn('F5', report['Warning'])
        self.assertTrue(Path(report['Path']).samefile(self.link))
        self.assertEqual(hashlib.sha256(self.exe.read_bytes()).hexdigest(), self.receipt.read_text())

    def test_conflicts_are_preserved(self):
        self.make_old_link('custom-argument')
        original = self.link.read_bytes()
        self.make_shortcut(ok=False)
        self.assertEqual(original, self.link.read_bytes())
        self.assertFalse(self.exe.exists())
        self.link.unlink()
        self.exe.write_bytes(b'unrelated file')
        self.make_shortcut(ok=False)
        self.assertEqual(self.exe.read_bytes(), b'unrelated file')
        self.assertFalse(self.link.exists())
        self.assertFalse(self.receipt.exists())

    def test_failure_before_link_commit_keeps_previous_shortcut(self):
        self.make_old_link()
        original = self.link.read_bytes()
        self.run_ps("""
function Send-TankSessionShellChange { [IO.File]::WriteAllText((Join-Path $env:TSA_DESKTOP 'unexpected'), 'event') }
function Get-TankSessionIconBytes { throw 'fixture icon unavailable' }
New-TankSessionDesktopShortcut $env:TSA_ROOT $env:TSA_DESKTOP
""", ok=False)
        self.assertEqual(original, self.link.read_bytes())
        self.assertEqual(set(self.desktop.iterdir()), {self.link})
        self.assertEqual(set(self.root.iterdir()), {self.batch, self.bootstrap})
