#requires -Version 5.1
[CmdletBinding()]
param([switch]$SmokeTest, [string]$ManagerRoot = $PSScriptRoot,
      [string]$SelectedGame = '', [string]$SelectedClient = '',
      [Nullable[bool]]$IncludePreview = $null, [string]$StartupNotice = '')

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'Manage-TankSession.ps1')
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$script:TsaBundle = Read-TankSessionBundle $PSScriptRoot
$script:TsaReleaseUrl = 'https://github.com/xeemoff/tanksession-analytics/releases'
$script:TsaButtons = @()
$script:TsaBusy = $false
$script:TsaRestart = $null
$script:TsaAvailable = $null
$script:TsaUpdateButton = $null
$script:TsaProgressText = ''
$script:TsaListedGame = ''
$script:TsaForm = New-Object Windows.Forms.Form
$script:TsaForm.Text = 'TankSession Analytics — управление'
$script:TsaForm.Size = New-Object Drawing.Size 860, 780
$script:TsaForm.MinimumSize = New-Object Drawing.Size 760, 680
$script:TsaForm.StartPosition = 'CenterScreen'
$script:TsaForm.Font = New-Object Drawing.Font 'Segoe UI', 10
$script:TsaForm.BackColor = [Drawing.Color]::FromArgb(246, 248, 251)
$script:TsaForm.AutoScaleMode = [Windows.Forms.AutoScaleMode]::Dpi

$layout = New-Object Windows.Forms.TableLayoutPanel
$layout.Dock = 'Fill'; $layout.Padding = New-Object Windows.Forms.Padding 22
$layout.ColumnCount = 1; $layout.RowCount = 10
$layout.AutoScroll = $true
$script:TsaForm.Controls.Add($layout)
$script:TsaForm.Add_FormClosing({ if ($script:TsaBusy) { $_.Cancel = $true } })

function Add-TsaLabel([string]$Text, [bool]$Title = $false) {
    $label = New-Object Windows.Forms.Label
    $label.Text = $Text; $label.AutoSize = $true
    $label.Margin = New-Object Windows.Forms.Padding 0, 6, 0, 12
    $label.MaximumSize = New-Object Drawing.Size 760, 0
    if ($Title) { $label.Font = New-Object Drawing.Font 'Segoe UI', 18, ([Drawing.FontStyle]::Bold) }
    $layout.Controls.Add($label)
}

function New-TsaRow {
    $row = New-Object Windows.Forms.FlowLayoutPanel
    $row.AutoSize = $true; $row.WrapContents = $true; $row.Dock = 'Top'
    $row.Margin = New-Object Windows.Forms.Padding 0, 0, 0, 12
    $layout.Controls.Add($row)
    return $row
}

function Add-TsaButton($Row, [string]$Text, [scriptblock]$Action) {
    $button = New-Object Windows.Forms.Button
    $button.Text = $Text; $button.AutoSize = $true
    $button.Padding = New-Object Windows.Forms.Padding 10, 5, 10, 5
    $button.Margin = New-Object Windows.Forms.Padding 0, 0, 10, 8
    $button.Add_Click($Action)
    $Row.Controls.Add($button)
    $script:TsaButtons += $button
}

function Write-TsaStatus([string]$Text) {
    $script:TsaStatus.AppendText($Text + [Environment]::NewLine + [Environment]::NewLine)
    $script:TsaStatus.SelectionStart = $script:TsaStatus.TextLength
    $script:TsaStatus.ScrollToCaret()
}

function Invoke-TsaAction([scriptblock]$Action) {
    if ($script:TsaBusy) { return }
    $script:TsaBusy = $true
    foreach ($button in $script:TsaButtons) { $button.Enabled = $false }
    $script:TsaPath.Enabled = $false; $script:TsaVersion.Enabled = $false; $script:TsaPreview.Enabled = $false
    $script:TsaForm.UseWaitCursor = $true
    try { & $Action }
    catch { Write-TsaStatus ('Операция остановлена: ' + $_.Exception.Message) }
    finally {
        $script:TsaForm.UseWaitCursor = $false
        foreach ($button in $script:TsaButtons) { $button.Enabled = $true }
        $script:TsaPath.Enabled = $true; $script:TsaVersion.Enabled = $true; $script:TsaPreview.Enabled = $true
        if ($null -ne $script:TsaUpdateButton) { $script:TsaUpdateButton.Enabled = $null -ne $script:TsaAvailable }
        $script:TsaBusy = $false
        if ($null -ne $script:TsaRestart) { $script:TsaForm.Close() }
    }
}

function Refresh-TsaBackups {
    $script:TsaBackups.Items.Clear()
    if (-not $script:TsaListedGame -or -not $script:TsaVersion.Text) { return }
    try {
        foreach ($path in @(Get-TankSessionPackageBackups $script:TsaListedGame $script:TsaVersion.Text)) {
            $null = $script:TsaBackups.Items.Add($path)
        }
    } catch { Write-TsaStatus ('Не удалось прочитать список копий. ' + $_.Exception.Message) }
    if ($script:TsaBackups.Items.Count -gt 0) { $script:TsaBackups.SelectedIndex = 0 }
}

function Refresh-TsaClientStatus {
    $script:TsaDependency.Text = ''
    if (-not $script:TsaPath.Text) { return }
    if (-not $script:TsaVersion.Text) {
        if ($script:TsaVersion.Items.Count -gt 1) {
            $script:TsaDependency.Text = 'В папке mods несколько версий. Выберите версию запущенного ранее клиента из списка.'
        }
        return
    }
    try {
        $destination = Get-TankSessionClientFolder $script:TsaPath.Text $script:TsaVersion.Text
        $info = Get-TankSessionGamefaceStatus $destination
        $script:TsaDependency.Text = $(if (@($script:TsaBundle.client_versions) -cnotcontains $script:TsaVersion.Text) {
            'Для выбранной версии игры нужен другой пакет TankSession. Нажмите «Проверить обновления». '
        }) + $info.Message
    } catch { $script:TsaDependency.Text = $_.Exception.Message }
}

function Refresh-TsaGame([string]$PreferredClient = '') {
    $versions = @($script:TsaBundle.client_versions)
    $game = ''
    if ($script:TsaPath.Text) {
        try {
            $game = Get-TankSessionGameRoot $script:TsaPath.Text
            $versions = @(Get-TankSessionClientVersions $game)
        } catch { $game = '' }
    }
    if ($game -and $game -eq $script:TsaListedGame -and -not $PreferredClient) { $PreferredClient = $script:TsaVersion.Text }
    $script:TsaListedGame = $game
    $script:TsaVersion.Items.Clear()
    foreach ($version in $versions) { $null = $script:TsaVersion.Items.Add($version) }
    if ($PreferredClient -and $script:TsaVersion.Items.Contains($PreferredClient)) { $script:TsaVersion.SelectedItem = $PreferredClient }
    elseif ($versions.Count -eq 1) { $script:TsaVersion.SelectedIndex = 0 }
    else { $script:TsaVersion.SelectedIndex = -1 }
    Refresh-TsaClientStatus
    if ($game -and $versions.Count -eq 0) { $script:TsaDependency.Text = 'В папке mods нет каталогов версий клиента.' }
    Refresh-TsaBackups
    if ($game) {
        try { Save-TankSessionGame $game }
        catch { Write-TsaStatus ('Не удалось запомнить папку игры. ' + $_.Exception.Message) }
    }
}

Add-TsaLabel ('TankSession Analytics ' + $script:TsaBundle.version) $true
Add-TsaLabel ('Клиент: ' + (@($script:TsaBundle.client_versions) -join ', ') +
    '. ' + $(if ($script:TsaBundle.native_validation -eq 'verified') { 'Игровая проверка записана.' } else { 'Предварительный выпуск: проверка этого пакета в игре ещё не завершена.' }) +
    ' Закройте игру и просмотр истории перед изменениями.')

$row = New-TsaRow
$script:TsaPath = New-Object Windows.Forms.ComboBox
$script:TsaPath.Text = $(if ($SelectedGame) { $SelectedGame } else { Read-TankSessionSavedGame })
$script:TsaPath.Width = 400; $script:TsaPath.AccessibleName = 'Папка игры'
$row.Controls.Add($script:TsaPath)
Add-TsaButton $row 'Выбрать папку…' {
    $dialog = New-Object Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Папка игры, содержащая mods и WorldOfTanks.exe / Tanki.exe'
    if ($dialog.ShowDialog($script:TsaForm) -eq 'OK') { $script:TsaPath.Text = $dialog.SelectedPath; Refresh-TsaGame }
    $dialog.Dispose()
}
Add-TsaButton $row 'Найти игру' {
    Invoke-TsaAction {
        $found = @(Find-TankSessionGames)
        $script:TsaPath.Items.Clear()
        foreach ($path in $found) { $null = $script:TsaPath.Items.Add($path) }
        if ($found.Count -eq 1) { $script:TsaPath.SelectedIndex = 0 }
        Write-TsaStatus ('Найдено папок: ' + $found.Count + '. Проверьте выбранную папку игры.')
        Refresh-TsaGame
    }
}

$row = New-TsaRow
$versionLabel = New-Object Windows.Forms.Label
$versionLabel.Text = 'Версия клиента'; $versionLabel.AutoSize = $true
$versionLabel.Padding = New-Object Windows.Forms.Padding 0, 7, 8, 0
$row.Controls.Add($versionLabel)
$script:TsaVersion = New-Object Windows.Forms.ComboBox
$script:TsaVersion.Width = 140; $script:TsaVersion.DropDownStyle = 'DropDownList'
$script:TsaVersion.AccessibleName = 'Версия клиента для установки'
$row.Controls.Add($script:TsaVersion)
Add-TsaButton $row 'Проверить' {
    Invoke-TsaAction {
        $result = Install-TankSessionBundle $PSScriptRoot $script:TsaPath.Text $script:TsaVersion.Text $true
        Write-TsaStatus ('Пакет, контрольные суммы и папка клиента проверены. ' + $result.Gameface.Message)
    }
}
Add-TsaButton $row 'Установить / обновить' {
    Invoke-TsaAction {
        $result = Install-TankSessionBundle $PSScriptRoot $script:TsaPath.Text $script:TsaVersion.Text
        Write-TsaStatus ('Установлена версия ' + $result.Version + '. История и настройки сохранены.' +
            $(if ($result.HistoryBackup) { "`r`nКопия данных: " + $result.HistoryBackup }) +
            $(if ($result.Backup) { "`r`nПрежний пакет: " + $result.Backup }) + [Environment]::NewLine + $result.Gameface.Message)
        Refresh-TsaBackups
    }
}
Add-TsaButton $row 'Удалить мод' {
    if ([Windows.Forms.MessageBox]::Show($script:TsaForm, 'Удалить пакеты TankSession из выбранной версии игры? История, настройки и резервные копии сохранятся.', 'Удаление мода', 'YesNo', 'Question') -ne 'Yes') { return }
    Invoke-TsaAction {
        $result = Set-TankSessionPackages $PSScriptRoot $script:TsaPath.Text $script:TsaVersion.Text
        Write-TsaStatus ('Удалены пакеты: ' + $result.Count + '. Копия: ' + $result.Backup)
        Refresh-TsaBackups
    }
}

Add-TsaButton $row 'Релизы OpenWG' { Start-Process 'https://gitlab.com/openwg/wot.gameface/-/releases' }
$script:TsaDependency = New-Object Windows.Forms.Label
$script:TsaDependency.AutoSize = $true
$script:TsaDependency.MaximumSize = New-Object Drawing.Size 700, 0
$script:TsaDependency.AccessibleName = 'Состояние Gameface'
$layout.Controls.Add($script:TsaDependency)

$row = New-TsaRow
$script:TsaBackups = New-Object Windows.Forms.ComboBox
$script:TsaBackups.Width = 550; $script:TsaBackups.DropDownStyle = 'DropDownList'
$script:TsaBackups.AccessibleName = 'Резервные копии пакетов'
$row.Controls.Add($script:TsaBackups)
Add-TsaButton $row 'Вернуть пакет' {
    Invoke-TsaAction {
        if ($script:TsaBackups.SelectedIndex -lt 0) { throw 'Выберите резервную копию пакета.' }
        $result = Set-TankSessionPackages $PSScriptRoot $script:TsaPath.Text $script:TsaVersion.Text $script:TsaBackups.Text
        Write-TsaStatus ('Предыдущий пакет восстановлен. Заменённый пакет сохранён: ' + $result.Backup)
        Refresh-TsaBackups
    }
}
$script:TsaPath.Add_SelectedIndexChanged({ Refresh-TsaGame })
$script:TsaPath.Add_Validated({ Refresh-TsaGame })
$script:TsaVersion.Add_SelectedIndexChanged({ Refresh-TsaClientStatus; Refresh-TsaBackups })

Add-TsaLabel 'История всех локальных аккаунтов и настройки: экспорт создаёт ZIP-снимок. Импорт заменяет файлы из снимка, предварительно сохраняя текущие данные. Архив содержит локальные ID; храните его как личный файл.'
$row = New-TsaRow
Add-TsaButton $row 'Экспорт / резервная копия…' {
    $dialog = New-Object Windows.Forms.SaveFileDialog
    $dialog.Filter = 'История TankSession (*.zip)|*.zip'
    $dialog.FileName = 'TankSession-history-' + [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '.zip'
    if ($dialog.ShowDialog($script:TsaForm) -eq 'OK') {
        $script:TsaArchive = $dialog.FileName
        Invoke-TsaAction {
            $result = Export-TankSessionHistory $script:TsaPath.Text $script:TsaArchive
            Write-TsaStatus ('Архив сохранён: ' + $result.Path + "`r`nSHA-256: " + $result.Sha256)
        }
    }
    $dialog.Dispose()
}
Add-TsaButton $row 'Импортировать снимок…' {
    $dialog = New-Object Windows.Forms.OpenFileDialog
    $dialog.Filter = 'История TankSession (*.zip)|*.zip'
    if ($dialog.ShowDialog($script:TsaForm) -eq 'OK') {
        $script:TsaArchive = $dialog.FileName
        if ([Windows.Forms.MessageBox]::Show($script:TsaForm, 'Заменить историю и настройки файлами из выбранного снимка? Перед заменой будет создана резервная копия. Бои из двух журналов не объединяются.', 'Импорт истории', 'YesNo', 'Question') -eq 'Yes') {
            Invoke-TsaAction {
                $result = Import-TankSessionHistory $script:TsaPath.Text $script:TsaArchive
                Write-TsaStatus ('Восстановлено файлов: ' + $result.Files + '. Предыдущие данные: ' + $result.Backup)
            }
        }
    }
    $dialog.Dispose()
}
Add-TsaButton $row 'Обновить список копий' { Invoke-TsaAction { Refresh-TsaBackups } }

$row = New-TsaRow
$script:TsaPreview = New-Object Windows.Forms.CheckBox
$script:TsaPreview.Text = 'Учитывать предварительные версии'; $script:TsaPreview.AutoSize = $true
$script:TsaPreview.Checked = $(if ($null -ne $IncludePreview) { [bool]$IncludePreview } else { $script:TsaBundle.channel -eq 'prerelease' })
$script:TsaPreview.Add_CheckedChanged({
    $script:TsaAvailable = $null
    if ($null -ne $script:TsaUpdateButton) { $script:TsaUpdateButton.Enabled = $false }
})
$row.Controls.Add($script:TsaPreview)
Add-TsaButton $row 'Проверить обновления' {
    Invoke-TsaAction {
        Write-TsaStatus 'Проверяю опубликованные выпуски на GitHub…'
        $script:TsaAvailable = $null
        $result = Get-TankSessionUpdate $script:TsaBundle.version $script:TsaPreview.Checked ${function:Update-TsaDownloadProgress}
        $script:TsaAvailable = $result.Available
        $script:TsaReleaseUrl = $result.Url
        Write-TsaStatus $(if ($result.Available) { 'Доступна версия ' + $result.Available + '. Нажмите «Скачать и обновить». Совместимость с выбранным клиентом будет проверена до установки.' } else { 'Более новая версия в выбранном канале не найдена.' })
    }
}
Add-TsaButton $row 'Скачать и обновить' {
    Invoke-TsaAction {
        if (-not $script:TsaAvailable) { throw 'Сначала проверьте обновления.' }
        $result = Install-TankSessionUpdate $PSScriptRoot $ManagerRoot $script:TsaPath.Text $script:TsaVersion.Text $script:TsaAvailable $script:TsaPreview.Checked ${function:Update-TsaDownloadProgress}
        Write-TsaStatus ('Обновлено до ' + $result.Version + '. История и настройки сохранены.' +
            $(if ($result.HistoryBackup) { [Environment]::NewLine + 'Копия данных: ' + $result.HistoryBackup }) +
            $(if ($result.Backup) { [Environment]::NewLine + 'Прежний пакет: ' + $result.Backup }))
        $script:TsaRestart = [PSCustomObject]@{ Restart = $true; Version = $result.Version; Game = $script:TsaPath.Text; Client = $script:TsaVersion.Text; IncludePreview = $script:TsaPreview.Checked }
    }
}
$script:TsaUpdateButton = $script:TsaButtons[-1]
$script:TsaUpdateButton.Enabled = $false
Add-TsaButton $row 'Страница выпуска' { Start-Process $script:TsaReleaseUrl }

$script:TsaProgress = New-Object Windows.Forms.Label
$script:TsaProgress.AutoSize = $true; $script:TsaProgress.Text = 'Готов к работе'
$layout.Controls.Add($script:TsaProgress)
function Update-TsaDownloadProgress([string]$Stage, [long]$Done, [long]$Total) {
    $script:TsaProgress.Text = $Stage + $(if ($Total -gt 0) { ' — ' + [Math]::Floor(100 * $Done / $Total) + '%' } else { '…' })
    if ($Stage -cne $script:TsaProgressText) { Write-TsaStatus ($Stage + '…'); $script:TsaProgressText = $Stage }
    [Windows.Forms.Application]::DoEvents()
}

$script:TsaStatus = New-Object Windows.Forms.TextBox
$script:TsaStatus.Multiline = $true; $script:TsaStatus.ReadOnly = $true
$script:TsaStatus.ScrollBars = 'Vertical'; $script:TsaStatus.Dock = 'Fill'
$script:TsaStatus.MinimumSize = New-Object Drawing.Size 680, 120
$script:TsaStatus.AccessibleName = 'Результаты операций'
$layout.Controls.Add($script:TsaStatus)
Write-TsaStatus 'Укажите папку игры или нажмите «Найти игру». «Проверить обновления» ищет выпуск; «Скачать и обновить» загружает его, проверяет и обновляет мод вместе с менеджером.'

Refresh-TsaGame $SelectedClient
if ($StartupNotice) { Write-TsaStatus $StartupNotice }

if ($SmokeTest) {
    [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
    [PSCustomObject]@{ Title = $script:TsaForm.Text; Buttons = $script:TsaButtons.Count; Client = $script:TsaVersion.Text; Version = $script:TsaBundle.version; Game = $script:TsaPath.Text; ManagerRoot = $ManagerRoot; IncludePreview = $script:TsaPreview.Checked; ClientStatus = $script:TsaDependency.Text; Status = 'constructed' } | ConvertTo-Json -Compress
} else { $null = $script:TsaForm.ShowDialog() }
$script:TsaForm.Dispose()
if ($null -ne $script:TsaRestart) { $script:TsaRestart }
