"""Exercise RC5 loader and F8 repairs with actual PowerShell and inert offline fixtures."""
import hashlib
import json
import os
from pathlib import Path
import tempfile
import unittest
import zipfile

import test_updater


@unittest.skipUnless(test_updater.POWERSHELL, 'Requires PowerShell for manager integration')
class GamefaceRepairTests(unittest.TestCase):
    q = staticmethod(test_updater.UpdateManagerTests.q)
    ps = test_updater.UpdateManagerTests.ps
    good = test_updater.UpdateManagerTests.good

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.game = Path(temp.name) / "Игра ' & test"
        self.installer = Path(__file__).resolve().parents[1] / 'installer'
        self.dest = self.game / 'mods/1.47.0.0'
        self.old = self.game / 'mods/1.46.0.0'
        self.dest.mkdir(parents=True)
        self.old.mkdir()
        (self.game / 'Tanki.exe').write_bytes(b'inert')
        self.name = 'net.openwg.gameface_1.2.2.mtmod'
        self.sample = b'synthetic, nonexecutable bytes'
        self.fixture = self.game / 'offline.bin'
        self.fixture.write_bytes(self.sample)
        self.config = self.game / 'mods/configs/tanksession_analytics/settings.json'
        self.config.parent.mkdir(parents=True)
        self.prefix = '$game=%s; $dest=%s; $config=%s; ' % (
            self.q(self.game), self.q(self.dest), self.q(self.config))
        self.pin = self.prefix + (
            '$fixture=Get-TankSessionOpenWGPin; $fixture.Hash=%s; $fixture.Length=%d; '
            'function Get-TankSessionOpenWGPin { $fixture }; ' %
            (self.q(hashlib.sha256(self.sample).hexdigest()), len(self.sample)))
        self.install = "Install-TankSessionOpenWG $game '1.47.0.0'"

    def test_local_verified_reuse_is_idempotent_and_offline(self):
        (self.old / self.name).write_bytes(self.sample)
        unrelated = self.dest / 'another.mtmod'
        unrelated.write_bytes(b'other')
        self.config.write_bytes(b'{}')
        result = self.good(self.pin + "function Receive-TankSessionFile { throw 'unexpected network' }; "
                           + self.install + ' | Out-Null; (' + self.install + ').Verified')
        self.assertEqual(result, 'True')
        self.assertEqual((self.dest / self.name).read_bytes(), self.sample)
        self.assertEqual((self.old / self.name).read_bytes(), self.sample)
        self.assertEqual(unrelated.read_bytes(), b'other')
        self.assertEqual(self.config.read_bytes(), b'{}')

    def test_network_fallback_validates_source_hash_and_concurrent_client(self):
        (self.old / self.name).write_bytes(b'invalid, ignored')
        transport = ("function Receive-TankSessionFile { param($Url,$Destination,$Limit,$Progress,$Stage,$Api,[switch]$OpenWG) "
                     "if ($Url -cne $fixture.PackageUrl -or -not $OpenWG -or $Api -or $Limit -ne $fixture.Length) "
                     "{ throw 'unexpected transport contract' }; [IO.File]::Copy(%s, $Destination) }; " % self.q(self.fixture))
        for _case, payload, extra, expected in (
                ('bad hash', b'X' * len(self.sample), '', 'SHA-256'),
                ('game opened', self.sample,
                 "$script:checks=0; function Assert-TankSessionGameStopped { $script:checks++; "
                 "if ($script:checks -eq 2) { throw 'running' } }; ", 'running')):
            with self.subTest(_case):
                self.fixture.write_bytes(payload)
                error = self.ps(self.pin + transport + extra + self.install)
                self.assertNotEqual(error.returncode, 0)
                self.assertIn(expected, error.stdout)
                self.assertEqual(list(self.dest.iterdir()), [])
        self.assertEqual(self.good(self.pin + transport + '(' + self.install + ').Verified'), 'True')

    def test_conflicts_unsupported_clients_and_lock_refuse_writes(self):
        target = self.dest / self.name
        target.write_bytes(b'same name, other bytes')
        self.assertNotEqual(self.ps(self.pin + self.install).returncode, 0)
        second = self.dest / 'net.openwg.gameface_9.9.9.mtmod'
        second.write_bytes(b'other release')
        for expression in (self.install, "Install-TankSessionOpenWG $game '1.46.0.0'"):
            self.assertNotEqual(self.ps(self.pin + expression).returncode, 0)
        self.assertEqual(target.read_bytes(), b'same name, other bytes')
        self.assertEqual(second.read_bytes(), b'other release')
        second.unlink()
        target.unlink()
        locked = self.ps(self.pin + '$held=Open-TankSessionRepairLock $game; try { '
                         + self.install + ' } finally { $held.Dispose() }')
        self.assertNotEqual(locked.returncode, 0)
        self.assertFalse(target.exists())

    def test_upstream_advisory_cannot_change_pinned_asset_or_redirect(self):
        result = self.good("""
            $pin=Get-TankSessionOpenWGPin
            Assert-TankSessionDownloadUri ([Uri]$pin.PackageUrl) $false $false $true
            Assert-TankSessionDownloadUri ([Uri]$pin.ReleasesUrl) $false $true $true
            foreach ($argsList in @(
                @($pin.PackageUrl,$true,$false), @($pin.ReleasesUrl,$false,$false),
                @($pin.PackageUrl.Replace('.mtmod','.wotmod'),$false,$false),
                @($pin.PackageUrl.Replace('gitlab.com','gitlab.com.example.org'),$false,$false))) {
                $refused=$false
                try { Assert-TankSessionDownloadUri ([Uri]$argsList[0]) $argsList[1] $argsList[2] $true }
                catch { $refused=$true }
                if (-not $refused) { throw 'untrusted URL accepted' }
            }
            function Receive-TankSessionFile {
                param($Url,$Destination,$Limit,$Progress,$Stage,$Api,[switch]$OpenWG)
                if (-not $OpenWG -or -not $Api -or $Url -cne $pin.ReleasesUrl) { throw 'unexpected advisory source' }
                [IO.File]::WriteAllText($Destination, '[{"tag_name":"v99.2.0"}]')
            }
            @((Get-TankSessionOpenWGRelease).Version,(Get-TankSessionOpenWGPin).Version,
                (Get-TankSessionOpenWGPin).Hash) | ConvertTo-Json -Compress
        """)
        self.assertEqual(json.loads(result), ['99.2.0', '1.2.2',
                         '2bb65f28663e3ab34b5a1102a1bbd1f6e17a65e1f6a898a8645c4ab732b50184'])

    def test_enable_f8_preserves_unknown_settings_and_exact_backup(self):
        doc = {'date': '2026-12-08T00:00:00Z', 'other': {'type': [123456789123456789, 'Привет']},
               'experimental_cache_recovery': True, 'experimental_gameface_ui': False}
        before = json.dumps(doc, indent=2, ensure_ascii=False).encode('utf-8-sig')
        self.config.write_bytes(before)
        result = json.loads(self.good(self.prefix + 'Enable-TankSessionF8 $game | ConvertTo-Json -Compress'))
        with zipfile.ZipFile(result['Backup']) as z:
            self.assertEqual(z.read('settings.json'), before)
        doc['experimental_gameface_ui'] = True
        self.assertEqual(json.loads(self.config.read_bytes()), doc)
        after = self.config.read_bytes()
        self.good(self.prefix + 'Enable-TankSessionF8 $game | Out-Null')
        self.assertEqual(self.config.read_bytes(), after)
        self.assertEqual(len(list((self.game / 'mods/tanksession_data_backups').glob('*.zip'))), 1)

    def test_missing_and_invalid_settings(self):
        self.good(self.prefix + 'Enable-TankSessionF8 $game | Out-Null')
        self.assertEqual(json.loads(self.config.read_bytes()), {'experimental_gameface_ui': True})
        self.config.write_bytes(b'{"experimental_cache_recovery":false}')
        self.good(self.prefix + 'Enable-TankSessionF8 $game | Out-Null')
        self.assertEqual(json.loads(self.config.read_bytes()),
                         {'experimental_gameface_ui': True, 'experimental_cache_recovery': False})
        for raw in (b'{bad}', b'{"experimental_gameface_ui":"false"}', b' ' * 4096 + b'{}',
                    b'{"experimental_gameface_ui":true,}', b'{"x":9e}', b'{}{}',
                    b'{"experimental_gameface_ui":true,"experimental_gameface_ui":false}'):
            with self.subTest(raw=raw[:64]):
                self.config.write_bytes(raw)
                self.assertNotEqual(self.ps(self.prefix + 'Enable-TankSessionF8 $game').returncode, 0)
                self.assertEqual(self.config.read_bytes(), raw)

    def test_local_diagnosis_uses_hash_latest_log_bounded_and_fixed_messages(self):
        package = self.dest / 'ru.tanksession.analytics_2.0.0-rc5.mtmod'
        package.write_bytes(b'synthetic')
        self.config.write_bytes(b'{"experimental_gameface_ui":false}')
        (self.old / self.name).write_bytes(self.sample)
        old_log = self.game / 'python.log'
        old_log.write_text('[TankSession] Gameface: window could not be opened', encoding='utf-8')
        os.utime(old_log, (1, 1))
        log = self.game / 'win64/python.log'
        log.parent.mkdir()
        log.write_bytes(b'[TankSession] Gameface: window could not be opened\n' + b'x' * 300000)
        check = (self.pin + '$bundle=@{package=%s; client_versions=@("1.47.0.0"); sha256=%s}; '
                 'Get-TankSessionF8Diagnosis $game "1.47.0.0" $bundle | ConvertTo-Json -Compress' %
                 (self.q(package.name), self.q(hashlib.sha256(package.read_bytes()).hexdigest())))
        diag = json.loads(self.good(check))
        self.assertTrue(diag['CanEnable'])
        self.assertTrue(diag['PackageMatches'])
        self.assertTrue(diag['Gameface']['CanInstall'])
        self.assertNotIn('об ошибке открытия', diag['Message'])
        with log.open('ab') as f:
            f.write(b'\n[TankSession] Started; local data path: SECRET_ID\n'
                    b'[TankSession] Gameface: experimental hangar window available on F8; SECRET_ID\n')
        recent = json.loads(self.good(check))
        self.assertIn('зарегистрировал окно F8', recent['Message'])
        self.assertNotIn('SECRET_ID', recent['Message'])
        package.write_bytes(b'wrong')
        self.assertFalse(json.loads(self.good(check))['PackageMatches'])
