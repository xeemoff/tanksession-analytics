"""Round-trip the Windows manager layout using an isolated user profile."""
import os
import shutil
import subprocess
import sys
import unittest
import zipfile

from test_release import ReleaseFixture


@unittest.skipUnless(sys.platform == 'win32' and shutil.which('powershell.exe'),
                     'Windows PowerShell 5.1 manager integration')
class ManagerLayoutTests(ReleaseFixture):
    def test_log_grip_and_window_preferences_survive_a_narrow_window(self):
        archive, _ = self.bundle()
        folder = self.root / 'layout manager'
        with zipfile.ZipFile(archive) as source:
            source.extractall(folder)
        manager = (folder / 'TankSession-Manager.ps1').read_text(encoding='utf-8-sig')
        setup, _ = manager.rsplit('if ($SmokeTest) {', 1)
        probe = folder / 'LayoutPreferences.ps1'
        probe.write_text(setup + r"""
$form = $script:TsaForm
$pane = $script:TsaLogPane
$grip = $script:TsaLogGrip
$form.TopLevel = $false
$surface = New-Object Windows.Forms.Panel
$surface.Size = New-Object Drawing.Size 2000, 1000
$surface.Controls.Add($form)
$form.Visible = $true
$surface.CreateControl()
[Windows.Forms.Application]::DoEvents()
$timer.Stop()
$scale = $form.CurrentAutoScaleDimensions.Width / 96.0
$wide = New-Object Drawing.Size ([int](1360 * $scale)), 620
$form.ClientSize = $wide
if (-not $grip.Visible -or -not $pane.Bounds.Contains($grip.Bounds)) { throw 'Missing side grip' }
if ($script:TsaPreferences.LogWidth -ne 0) { throw 'Expected automatic log width on first launch' }

# Exercise the actual keyboard handler without injecting keystrokes into the desktop.
$press = [Windows.Forms.Control].GetMethod('OnKeyDown', [Reflection.BindingFlags]'NonPublic, Instance')
$auto = $pane.Width
$null = $press.Invoke($grip, @([Windows.Forms.KeyEventArgs]::new('Left')))
if ($pane.Width -le $auto) { throw 'Left did not widen the pane' }
$null = $press.Invoke($grip, @([Windows.Forms.KeyEventArgs]::new('Home')))
if ($pane.Width -ne $auto -or $script:TsaPreferences.LogWidth -ne 0) { throw 'Home did not reset width' }

Set-TsaLogWidth ([int](430 * $scale))
$preferred = $pane.Width
$form.ClientSize = New-Object Drawing.Size ([int](1120 * $scale)), 620
if ($pane.Width -ge $preferred -or $layout.Width -lt 779 * $scale) { throw 'Side pane squeezed settings' }
$form.ClientSize = New-Object Drawing.Size ([int](830 * $scale)), 620
if ($grip.Visible -or $pane.Dock -ne 'Bottom') { throw 'Unexpected grip below settings' }
$normal = $form.Size
# Save while the log is pinned below. Only this explicit save uses the temp profile.
$SmokeTest = $false
Save-TsaWindowSize
$SmokeTest = $true
$script:TsaPreferences = Read-TankSessionPreferences
if ($script:TsaPreferences.LogWidth -ne 430) { throw 'Lost preferred width on disk' }
$form.ClientSize = $wide
if ($pane.Width -ne $preferred -or -not $grip.Visible) { throw 'Preferred width not restored' }
Restore-TsaWindowSize
$area = [Windows.Forms.Screen]::FromPoint([Windows.Forms.Cursor]::Position).WorkingArea
if ([Math]::Abs($form.Width - [Math]::Min($area.Width, $normal.Width)) -gt 2 -or
    [Math]::Abs($form.Height - [Math]::Min($area.Height, $normal.Height)) -gt 2) {
    throw "Window size mismatch. Saved $normal, restored $($form.Size)"
}
$timer.Dispose()
$script:TsaHints.Dispose()
$surface.Dispose()
'layout restored'
""", encoding='utf-8-sig')
        profile = self.root / 'layout profile'
        profile.mkdir()
        result = subprocess.run(['powershell.exe', '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass',
                                 '-File', str(probe), '-SmokeTest'],
                                env=dict(os.environ, LOCALAPPDATA=str(profile)),
                                capture_output=True, timeout=60)
        self.assertEqual(result.returncode, 0, (result.stdout, result.stderr))
        self.assertEqual(result.stdout.strip(), b'layout restored')
