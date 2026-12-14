"""Exercise the RC5 manager's decisions on real folders using PowerShell."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'installer' / 'Manage-TankSession.ps1'
PS = shutil.which('powershell.exe') if sys.platform == 'win32' else os.environ.get('TANKSESSION_TEST_POWERSHELL')


@unittest.skipUnless(PS, 'Requires PowerShell')
class ManagerAutomationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.game = self.root / "Tanki & 'games'"
        self.active = self.game / 'mods' / '1.47.0.0'
        self.active.mkdir(parents=True)
        (self.game / 'mods' / '2.0.0.0').mkdir()
        (self.game / 'WorldOfTanks.exe').write_bytes(b'fixture')
        self.appdata = self.root / 'appdata'
        self.appdata.mkdir()

    def run_ps(self, code, ok=True):
        env = dict(os.environ, LOCALAPPDATA=str(self.appdata), TSA_GAME=str(self.game), TSA_SCRIPT=str(SCRIPT))
        command = (". $env:TSA_SCRIPT; [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false;"
                   "$versions=@(Get-TankSessionClientVersions $env:TSA_GAME); "
                   "try { & { " + code + " } | ConvertTo-Json -Depth 6 -Compress } "
                   "catch { Write-Output $_.Exception.Message; exit 1 }")
        result = subprocess.run([PS, '-NoProfile', '-NonInteractive', '-Command', command], env=env,
                                capture_output=True, text=True, encoding='utf-8', timeout=30)
        if not ok:
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            return
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return json.loads(result.stdout) if result.stdout.strip() else None

    def detect(self):
        return self.run_ps('Get-TankSessionActiveClient $env:TSA_GAME $versions')

    def test_metadata_not_maximum_directory(self):
        self.assertEqual(self.detect()['State'], 'unknown')
        (self.game / 'paths.xml').write_text('<Paths><Path>./res_mods/1.47.0.0/</Path><Path>./packages</Path></Paths>')
        self.assertEqual(self.detect()['Version'], self.active.name)
        version = self.game / 'version.xml'
        version.write_text('<root><version>v.1.47.0.0 #1234</version></root>')
        self.assertEqual(self.detect()['Version'], self.active.name)
        version.write_text('<root><version>2.0.0.0</version></root>')
        self.assertEqual(self.detect()['State'], 'conflict')
        (self.game / 'paths.xml').unlink()
        version.write_text('<root><version>1.99.0.0</version></root>')
        self.assertEqual(self.detect()['State'], 'absent')
        version.write_text('<!DOCTYPE v [<!ENTITY x "2.0.0.0">]><version>&x;</version>')
        self.assertEqual(self.detect()['State'], 'unreadable')

    def test_legacy_path_preferences_and_patch(self):
        self.run_ps("Save-TankSessionGame $env:TSA_GAME;"
                    "$p=Read-TankSessionPreferences; $p.Client='1.47.0.0'; $p.Folders=$versions -join ',';"
                    "$p.IncludePreview=$false; $p.AutoCheck=$false; $p.BackupDays=0; $p.Retain=2; Save-TankSessionPreferences $p")
        p = self.run_ps('Read-TankSessionPreferences')
        self.assertTrue(self.game.samefile(p['Game']))
        self.assertEqual((p['AutoCheck'], p['IncludePreview'], p['BackupDays'], p['Retain']),
                         (False, False, 0, 2))
        pick = ("$p=Read-TankSessionPreferences; $game=Get-TankSessionGameRoot $env:TSA_GAME; "
                "$found=Get-TankSessionActiveClient $game $versions; "
                "Select-TankSessionClient $found $versions $game $p")
        self.assertEqual(self.run_ps(pick), self.active.name)
        (self.game / 'mods' / '1.48.0.0').mkdir()
        self.assertEqual(self.run_ps(pick), '')
        (self.game / 'version.xml').write_text('<version>1.48.0.0</version>')
        self.assertEqual(self.run_ps(pick), '1.48.0.0')
        (self.game / 'paths.xml').write_text('<Paths><Path>./mods/1.47.0.0</Path></Paths>')
        self.assertEqual(self.run_ps(pick), '')
        self.assertEqual(self.run_ps(pick + " '2.0.0.0'"), '2.0.0.0')

    def test_prepare_capture_only_f8_repair_and_future_version(self):
        bundle = ("$bundle=[pscustomobject]@{version='2.0.0-rc5';package='ru.tanksession.analytics_2.0.0-rc5.mtmod';"
                  "sha256='" + '0' * 64 + "';client_versions=@('1.47.0.0')}; ")
        plan = bundle + "Get-TankSessionPreparation $env:TSA_GAME '1.47.0.0' $bundle '' "
        capture = self.run_ps(plan + '$false')
        self.assertEqual((capture['Install'], capture['Loader'], capture['Enable']), (True, False, False))
        f8 = self.run_ps(plan + '$true')
        self.assertEqual((f8['Install'], f8['Loader'], f8['Enable']), (True, True, True))
        self.assertEqual(len(f8['Steps']), 3)
        (self.active / 'net.openwg.gameface_9.0.0.mtmod').write_bytes(b'unknown')
        f8 = self.run_ps(plan + '$true')
        self.assertFalse(f8['Loader'] or f8['Enable'])
        (self.active / 'ru.tanksession.analytics_3.0.0.mtmod').write_bytes(b'newer')
        self.run_ps(plan + '$false', ok=False)
        self.run_ps(bundle + "Get-TankSessionPreparation $env:TSA_GAME '2.0.0.0' $bundle '' $false", ok=False)
        future = self.run_ps(bundle + "Get-TankSessionPreparation $env:TSA_GAME '2.0.0.0' $bundle '3.0.0' $true")
        self.assertEqual((future['Install'], future['Loader'], future['Enable']), (True, False, False))

    def test_expired_network_results_and_independent_backup(self):
        # Execute the GUI's actual runspace and completion handlers without a
        # desktop or network. Only the three external operations are replaced.
        manager = SCRIPT.with_name('TankSession-Manager.ps1').read_text(encoding='utf-8-sig')
        worker_functions = manager[manager.index('function Start-TsaWorker('):manager.index('function Invoke-TsaPreparation')]
        (self.appdata / 'Workers.ps1').write_text(worker_functions, encoding='utf-8-sig')
        (self.appdata / SCRIPT.name).write_text("""
function Get-TankSessionUpdate($version, $preview) {
    [PSCustomObject]@{ Available = $(if ($preview) {'preview'} else {'stable'}); Url = 'test' }
}
function Get-TankSessionOpenWGRelease { throw 'offline' }
function Invoke-TankSessionScheduledBackup($game, $days) {
    [PSCustomObject]@{ Message = "backup $days $game"; Path=$null }
}
""", encoding='utf-8-sig')
        state = self.run_ps("""
. (Join-Path $env:LOCALAPPDATA 'Workers.ps1')
$SmokeTest = $false
$script:TsaBundle = @{version='2.0.0-rc5'}
$script:TsaPreview = @{Checked=$true}
$script:TsaUpdateButton = @{Enabled=$false}
$script:TsaBackupDays = @{Value=7}
$script:TsaBusy = $false
$script:TsaListedGame = $env:TSA_GAME
$script:TsaWorkers = @{}
$script:messages = @()
function Write-TsaStatus($message) { $script:messages += $message }
Start-TsaChecks
Start-TsaWorker Backup
$script:TsaPreview.Checked = $false
Start-TsaChecks
for ($i=0; $i -lt 200 -and $script:TsaWorkers.Count; $i++) {
    Start-Sleep -Milliseconds 30
    Receive-TsaWorkers
}
@{ Available=$script:TsaAvailable; Enabled=$script:TsaUpdateButton.Enabled; Count=$script:TsaWorkers.Count; Messages=$script:messages }
""")
        self.assertEqual((state['Available'], state['Enabled'], state['Count']), ('stable', True, 0))
        self.assertTrue(any('offline' in msg for msg in state['Messages']))
        self.assertIn('backup 7 ' + str(self.game), state['Messages'])
        self.assertFalse(any('preview' in msg for msg in state['Messages']))

    def test_visible_dependency_label_refreshes_after_operation(self):
        manager = SCRIPT.with_name('TankSession-Manager.ps1').read_text(encoding='utf-8-sig')
        action = manager[manager.index('function Invoke-TsaAction'):manager.index('function Refresh-TsaBackups')]
        status = manager[manager.index('function Refresh-TsaClientStatus'):manager.index('function Refresh-TsaGame')]
        (self.appdata / 'Label.ps1').write_text(action + status, encoding='utf-8-sig')
        result = self.run_ps("""
. (Join-Path $env:LOCALAPPDATA 'Label.ps1')
$script:TsaButtons = @()
$script:TsaBusy = $false
$script:TsaRestart = $null
$script:TsaUpdateButton = $null
$script:TsaListedGame = $env:TSA_GAME
$script:TsaDetection = @{ Message='detected'; Version='1.47.0.0' }
$script:TsaBundle = @{ client_versions=@('1.47.0.0') }
$script:TsaForm = @{ UseWaitCursor=$false }
$script:TsaDependency = $script:TsaProgress = @{Text=''}
$script:TsaVersion = @{Text='1.47.0.0';Enabled=$true}
$script:TsaPreview = $script:TsaBackupDays = $script:TsaRetain = $script:TsaAutoCheck = $script:TsaPrepareF8 = @{Enabled=$true}
function Refresh-TsaBackups {}
$script:TsaPath = @{ Text=$env:TSA_GAME; Enabled=$true }
$script:TsaCheckedPath = $script:TsaPath.Text
function Set-TsaInstallIndicators($package, $loader) {}
function Write-TsaStatus($text) { throw $text }
Refresh-TsaClientStatus
$before = $script:TsaDependency.Text
Invoke-TsaAction {
    [IO.File]::WriteAllText((Join-Path (Get-TankSessionClientFolder $env:TSA_GAME '1.47.0.0') 'net.openwg.gameface_1.2.2.mtmod'), 'fixture')
}
$after = $script:TsaDependency.Text
$script:TsaPath.Text = 'uncommitted edit'
Refresh-TsaClientStatus
@{Before=$before; After=$after; Edited=$script:TsaDependency.Text}
""")
        self.assertNotEqual(result['Before'], result['After'])
        self.assertIn('1.2.2', result['After'])
        self.assertNotIn('1.2.2', result['Edited'])
        self.assertIn('Подтвердите выбор папки', result['Edited'])

    def test_selection_guard_between_preview_and_write(self):
        selection = "Get-TankSessionClientSelection $env:TSA_GAME '1.47.0.0'"
        signature = self.run_ps(selection)
        (self.game / 'mods' / '1.48.0.0').mkdir()
        self.run_ps(selection + " '" + signature + "'", ok=False)
        (self.game / 'version.xml').write_text('<version>1.55.0.0</version>')
        self.run_ps(selection, ok=False)
        (self.game / 'version.xml').write_text('<version>1.48.0.0</version>')
        self.run_ps(selection, ok=False)
