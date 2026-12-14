"""Check the real WinForms log colours, theme and status badges off-screen."""
import json
import os
import shutil
import subprocess
import sys
import unittest
import zipfile

from test_release import ReleaseFixture


def luminance(argb):
    def linear(shift):
        channel = ((argb >> shift) & 255) / 255.0
        return channel / 12.92 if channel <= 0.04045 else ((channel + 0.055) / 1.055) ** 2.4

    return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)


@unittest.skipUnless(sys.platform == 'win32' and shutil.which('powershell.exe'),
                     'Windows PowerShell 5.1 manager integration')
class ManagerThemeTests(ReleaseFixture):
    def test_log_and_badges_across_theme_changes(self):
        archive, _ = self.bundle()
        folder = self.root / 'theme manager'
        with zipfile.ZipFile(archive) as source:
            source.extractall(folder)
        manager = (folder / 'TankSession-Manager.ps1').read_text(encoding='utf-8-sig')
        setup, _ = manager.rsplit('if ($SmokeTest) {', 1)
        probe = folder / 'ThemeProbe.ps1'
        probe.write_text(setup + r"""
$form = $script:TsaForm
$form.TopLevel = $false
$surface = New-Object Windows.Forms.Panel
$surface.Size = New-Object Drawing.Size 2000, 1000
$surface.Controls.Add($form)
$form.Visible = $true
$surface.CreateControl()
[Windows.Forms.Application]::DoEvents()
$timer.Stop()
$log = $script:TsaStatus
if ($log -isnot [Windows.Forms.RichTextBox]) { throw 'Expected a formatted log' }

function Read-SampleColor([string]$sample) {
    if ($log.Find($sample) -lt 0) { throw "Missing log entry $sample" }
    if ($log.SelectionColor.IsEmpty) { throw "Missing colour for $sample" }
    return $log.SelectionColor.ToArgb()
}
function Read-Palette {
    return @{ background = $log.BackColor.ToArgb()
              success = (Read-SampleColor 'OK sample')
              error = (Read-SampleColor 'Error sample') }
}
function Assert-ThemeCaption([string]$expected) {
    $toggle = $script:TsaTheme
    if ($toggle.Text -cne $expected) { throw "Wrong theme caption: $($toggle.Text)" }
    $textWidth = [Windows.Forms.TextRenderer]::MeasureText($expected, $toggle.Font).Width
    $available = $toggle.ClientSize.Width - $toggle.Padding.Horizontal - 2 * $toggle.FlatAppearance.BorderSize
    if ($available -lt $textWidth) { throw "Clipped theme caption: $available pixels for $textWidth" }
}
function Find-ClearButton($parent) {
    foreach ($child in $parent.Controls) {
        if ($child -is [Windows.Forms.Button] -and $child.Text -eq 'Очистить') { $child }
        if ($child.HasChildren) { Find-ClearButton $child }
    }
}

$script:TsaTheme.Checked = $false
Assert-ThemeCaption 'Тёмная тема'
$themeWidth = $script:TsaTheme.Width
Write-TsaStatus 'OK sample' Success
Write-TsaStatus 'Error sample' Error
$saved = $log.Text
foreach ($sample in @('OK sample', 'Error sample')) {
    if ($saved -notmatch ('\d{2}:\d{2}:\d{2}[^\r\n]*' + $sample)) { throw "Missing timestamp for $sample" }
}
$light = Read-Palette
Set-TsaInstallIndicators ([pscustomobject]@{Matches=$true;Count=1;Message='OK'}) ([pscustomobject]@{Verified=$true;State='present';Message='OK'})
# Allow the actual theme handler to save into this test's empty LOCALAPPDATA.
$SmokeTest = $false
$script:TsaTheme.Checked = $true
$SmokeTest = $true
Assert-ThemeCaption 'Светлая тема'
if ($script:TsaTheme.Width -ne $themeWidth) { throw 'Theme toggle moved the shortcut button' }
if (-not $script:TsaPreferences.DarkMode -or -not (Read-TankSessionPreferences).DarkMode) {
    throw 'Dark mode preference did not persist'
}
if ($log.Text -cne $saved) { throw 'Changing theme changed log text' }
$dark = Read-Palette
if ($script:TsaPackageIndicator.Tag -ne 'Success' -or $script:TsaLoaderIndicator.Tag -ne 'Success') {
    throw 'Verified indicators did not survive the theme change'
}
Set-TsaInstallIndicators $null $null
if ($script:TsaPackageIndicator.Tag -eq 'Success' -or $script:TsaLoaderIndicator.Tag -eq 'Success') {
    throw 'Unverified selection retained a success badge'
}
$clear = @(Find-ClearButton $form)
if ($clear.Count -ne 1) { throw 'Expected one Clear button' }
$clear[0].PerformClick()
$script:TsaTheme.Checked = $false
if ($log.Text.Contains('OK sample') -or $log.Text.Contains('Error sample')) { throw 'Cleared records returned' }
$timer.Dispose()
$script:TsaHints.Dispose()
$surface.Dispose()
@{ light = $light; dark = $dark } | ConvertTo-Json -Compress
""", encoding='utf-8-sig')
        profile = self.root / 'theme profile'
        profile.mkdir()
        result = subprocess.run(['powershell.exe', '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass',
                                 '-File', str(probe), '-SmokeTest'],
                                env=dict(os.environ, LOCALAPPDATA=str(profile)),
                                capture_output=True, timeout=60)
        self.assertEqual(result.returncode, 0, (result.stdout, result.stderr))
        palettes = json.loads(result.stdout)
        light, dark = palettes['light'], palettes['dark']
        self.assertGreater(luminance(light['background']), luminance(dark['background']))
        for key in ('success', 'error'):
            self.assertNotEqual(light[key], dark[key])
        for palette in (light, dark):
            self.assertNotEqual(palette['success'], palette['error'])
            for key in ('success', 'error'):
                low, high = sorted(map(luminance, (palette[key], palette['background'])))
                self.assertGreaterEqual((high + 0.05) / (low + 0.05), 4.5, palette)
