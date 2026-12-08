"""Real snapshot/retention transactions on a synthetic installation."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

INSTALLER = Path(__file__).resolve().parents[1] / 'installer' / 'Install-TankSession.ps1'
POWERSHELL = shutil.which('powershell.exe') if sys.platform == 'win32' else os.environ.get('TANKSESSION_TEST_POWERSHELL')


@unittest.skipUnless(POWERSHELL, 'Requires PowerShell')
class PeriodicBackupTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.game = self.root / 'game'
        self.data = self.game / 'mods/configs/tanksession_analytics'
        self.data.mkdir(parents=True)
        (self.data / 'battles.jsonl').write_bytes(b'first\n')
        (self.data / 'battles.jsonl.pending.jsonl').write_bytes(b'pending\n')

    def run_ps(self, command, expect_ok=True, **paths):
        env = dict(os.environ, TSA_GAME=str(self.game), TSA_SCRIPT=str(INSTALLER))
        env.update({key: str(value) for key, value in paths.items()})
        cmd = (". $env:TSA_SCRIPT; [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false; "
               "try { & { " + command + " } | ConvertTo-Json -Compress -Depth 5 } "
               "catch { Write-Output $_.Exception.Message; exit 1 }")
        result = subprocess.run([POWERSHELL, '-NoProfile', '-NonInteractive', '-Command', cmd],
                                env=env, capture_output=True, text=True, encoding='utf-8', timeout=60)
        if expect_ok:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            return json.loads(result.stdout) if result.stdout.strip() else None
        self.assertNotEqual(result.returncode, 0, result.stdout)

    def test_interval_recovery_and_portable_export(self):
        snapshot = Path(self.run_ps('Invoke-TankSessionScheduledBackup $env:TSA_GAME 7')['Path'])
        self.assertEqual(self.run_ps('Invoke-TankSessionScheduledBackup $env:TSA_GAME 7')['Path'], str(snapshot))
        (self.data / 'battles.jsonl.pending.jsonl').write_bytes(b'latest pending\n')
        saved = self.run_ps('Import-TankSessionHistory $env:TSA_GAME $env:COPY', COPY=snapshot)['Backup']
        self.assertEqual((self.data / 'battles.jsonl.pending.jsonl').read_bytes(), b'pending\n')
        with zipfile.ZipFile(saved) as backup:
            self.assertEqual(backup.read('battles.jsonl.pending.jsonl'), b'latest pending\n')
        other = self.root / 'second game'
        (other / 'mods').mkdir(parents=True)
        self.run_ps('Import-TankSessionHistory $env:SECOND $env:COPY', False, SECOND=other, COPY=snapshot)
        self.assertFalse((other / 'mods/configs').exists())
        exported = self.root / 'portable.zip'
        self.run_ps('Export-TankSessionHistory $env:TSA_GAME $env:DEST', DEST=exported)
        with zipfile.ZipFile(exported) as archive:
            self.assertNotIn('battles.jsonl.pending.jsonl', archive.namelist())
            self.assertEqual(json.loads(archive.read('history-manifest.json'))['schema'], 1)

    def test_restore_empty_local_queue_keeps_current_queue_in_safety_copy(self):
        pending = self.data / 'battles.jsonl.pending.jsonl'
        pending.unlink()
        snapshot = self.run_ps('Invoke-TankSessionScheduledBackup $env:TSA_GAME 7')['Path']
        pending.write_bytes(b'new pending')
        result = self.run_ps('Import-TankSessionHistory $env:TSA_GAME $env:COPY', COPY=snapshot)
        self.assertFalse(pending.exists())
        with zipfile.ZipFile(result['Backup']) as backup:
            self.assertEqual(backup.read(pending.name), b'new pending')

    def test_running_game_and_disabled_interval(self):
        self.assertIsNone(self.run_ps('Invoke-TankSessionScheduledBackup $env:TSA_GAME 0')['Path'])
        result = self.run_ps("function Get-Process { 'WorldOfTanks' }; Invoke-TankSessionScheduledBackup $env:TSA_GAME 1")
        self.assertIsNone(result['Path'])
        self.assertFalse((self.game / 'mods/tanksession_data_backups').exists())

    def test_cleanup_requires_matching_preview_and_keeps_a_verified_copy(self):
        new = Path(self.run_ps('Invoke-TankSessionScheduledBackup $env:TSA_GAME 7')['Path'])
        earlier = new.with_name('periodic-20000101-000000-' + 'a' * 32 + '.zip')
        shutil.copyfile(new, earlier)
        broken = new.with_name('periodic-20990101-000000-' + 'b' * 32 + '.zip')
        broken.write_bytes(b'corrupt')
        invalid_date = new.with_name('periodic-20990101-000000-' + 'c' * 32 + '.zip')
        with zipfile.ZipFile(new) as source, zipfile.ZipFile(invalid_date, 'w') as damaged:
            for entry in source.infolist():
                raw = source.read(entry.filename)
                if entry.filename == 'history-manifest.json':
                    manifest = json.loads(raw)
                    manifest['created_at'] = 'unknown'
                    raw = json.dumps(manifest).encode()
                damaged.writestr(entry, raw)
        fresh = self.run_ps('Invoke-TankSessionScheduledBackup $env:TSA_GAME 7')
        self.assertEqual(fresh['Path'], str(new))
        manual = new.with_name('manual.zip')
        shutil.copyfile(new, manual)
        self.assertEqual(self.run_ps('Get-TankSessionPruneCandidates $env:TSA_GAME 1'), str(earlier))
        self.run_ps('Remove-TankSessionPruneCandidates $env:TSA_GAME 1 @($env:OLD,$env:NEW)', False,
                    OLD=earlier, NEW=new)
        self.assertTrue(earlier.exists())
        self.run_ps('Remove-TankSessionPruneCandidates $env:TSA_GAME 1 @($env:OLD)', OLD=earlier)
        self.assertFalse(earlier.exists())
        self.assertTrue(new.exists() and manual.exists() and broken.exists() and invalid_date.exists())
