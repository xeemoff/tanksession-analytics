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
$script:TsaFolders = ''
$script:TsaDetection = [PSCustomObject]@{ State = 'unknown'; Version = ''; Message = '' }
$script:TsaPreferences = Read-TankSessionPreferences
$script:TsaWorkers = @{}
$script:TsaChangingGame = $false
$script:TsaShown = $false
$script:TsaForm = New-Object Windows.Forms.Form
$script:TsaForm.Text = 'TankSession Analytics — управление'
$script:TsaForm.StartPosition = 'CenterScreen'
$script:TsaForm.Font = New-Object Drawing.Font 'Segoe UI', 10
$script:TsaForm.BackColor = [Drawing.Color]::FromArgb(246, 248, 251)
$script:TsaForm.AutoScaleMode = [Windows.Forms.AutoScaleMode]::Dpi
$work = [Windows.Forms.Screen]::FromPoint([Windows.Forms.Cursor]::Position).WorkingArea
$scale = $script:TsaForm.CurrentAutoScaleDimensions.Width / 96.0
$script:TsaForm.MinimumSize = New-Object Drawing.Size ([Math]::Min(760, $work.Width)), ([Math]::Min(540, $work.Height))
$script:TsaForm.Size = New-Object Drawing.Size ([Math]::Min([int](1240 * $scale), $work.Width)), ([Math]::Min([int](840 * $scale), $work.Height))

$layout = New-Object Windows.Forms.TableLayoutPanel
$layout.Dock = 'Fill'; $layout.Padding = New-Object Windows.Forms.Padding 22
$layout.ColumnCount = 1; $layout.RowCount = 0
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

$script:TsaHints = New-Object Windows.Forms.ToolTip
$script:TsaHints.InitialDelay = 450
$script:TsaHints.ReshowDelay = 150
$script:TsaHints.AutoPopDelay = 15000

function Set-TsaHint($Control, [string]$Hint) {
    $Control.AccessibleDescription = $Hint
    $script:TsaHints.SetToolTip($Control, $Hint.Replace('. ', ".`r`n"))
}

function Add-TsaButton($Row, [string]$Text, [string]$Hint, [scriptblock]$Action) {
    $button = New-Object Windows.Forms.Button
    $button.Text = $Text; $button.AutoSize = $true
    $button.Padding = New-Object Windows.Forms.Padding 10, 5, 10, 5
    $button.Margin = New-Object Windows.Forms.Padding 0, 0, 10, 8
    Set-TsaHint $button $Hint
    $button.Add_Click($Action)
    $Row.Controls.Add($button)
    $script:TsaButtons += $button
}

function Write-TsaStatus([string]$Text) {
    # Keep the last line of the message, rather than an empty line, at the caret.
    if ($script:TsaStatus.TextLength) { $Text = [Environment]::NewLine + [Environment]::NewLine + $Text }
    $script:TsaStatus.AppendText($Text)
    $script:TsaStatus.SelectionStart = $script:TsaStatus.TextLength
    $script:TsaStatus.ScrollToCaret()
}

function Invoke-TsaAction([scriptblock]$Action) {
    if ($script:TsaBusy) { return }
    $script:TsaBusy = $true
    foreach ($button in $script:TsaButtons) { $button.Enabled = $false }
    $script:TsaPath.Enabled = $false; $script:TsaVersion.Enabled = $false; $script:TsaPreview.Enabled = $false
    foreach ($control in @($script:TsaBackupDays, $script:TsaRetain, $script:TsaAutoCheck, $script:TsaPrepareF8)) { $control.Enabled = $false }
    $script:TsaForm.UseWaitCursor = $true
    try { & $Action }
    catch { Write-TsaStatus ('Операция остановлена: ' + $_.Exception.Message) }
    finally {
        $script:TsaForm.UseWaitCursor = $false
        $script:TsaProgress.Text = 'Готов к работе'; $script:TsaProgressText = ''
        foreach ($button in $script:TsaButtons) { $button.Enabled = $true }
        $script:TsaPath.Enabled = $true; $script:TsaVersion.Enabled = $true; $script:TsaPreview.Enabled = $true
        if ($null -ne $script:TsaUpdateButton) { $script:TsaUpdateButton.Enabled = $null -ne $script:TsaAvailable }
        foreach ($control in @($script:TsaBackupDays, $script:TsaRetain, $script:TsaAutoCheck, $script:TsaPrepareF8)) { $control.Enabled = $true }
        Refresh-TsaClientStatus
        Refresh-TsaBackups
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

function Save-TsaPreferences {
    if ($script:TsaListedGame) {
        $script:TsaPreferences.Game = $script:TsaListedGame
        $script:TsaPreferences.Client = $script:TsaVersion.Text
        $script:TsaPreferences.Folders = $script:TsaFolders
    }
    $script:TsaPreferences.IncludePreview = $script:TsaPreview.Checked
    $script:TsaPreferences.AutoCheck = $script:TsaAutoCheck.Checked
    $script:TsaPreferences.BackupDays = [int]$script:TsaBackupDays.Value
    $script:TsaPreferences.Retain = [int]$script:TsaRetain.Value
    try { Save-TankSessionPreferences $script:TsaPreferences } catch { Write-TsaStatus ('Не удалось сохранить настройки менеджера. ' + $_.Exception.Message) }
}

function Refresh-TsaClientStatus {
    $script:TsaDependency.Text = $script:TsaDetection.Message
    if (-not $script:TsaListedGame -or -not $script:TsaVersion.Text) { return }
    try {
        $destination = Get-TankSessionClientFolder $script:TsaListedGame $script:TsaVersion.Text
        $info = Get-TankSessionGamefaceStatus $destination
        $detail = if ($script:TsaDetection.Version -ceq $script:TsaVersion.Text) {
            $script:TsaDetection.Message
        } else { 'Версия клиента выбрана вручную.' }
        if (@($script:TsaBundle.client_versions) -cnotcontains $script:TsaVersion.Text) {
            $detail += ' Для выбранной версии игры нужен другой пакет TankSession. Нажмите «Проверить обновления».'
        }
        $script:TsaDependency.Text = $detail + [Environment]::NewLine + $info.Message
    } catch { $script:TsaDependency.Text = $_.Exception.Message }
}

function Refresh-TsaGame([string]$PreferredClient = '') {
    $previous = $script:TsaListedGame
    $game = ''
    $versions = @()
    $detection = [PSCustomObject]@{ State = 'unknown'; Version = ''; Message = 'Выберите папку игры.' }
    if ($script:TsaPath.Text) {
        try {
            $game = Get-TankSessionGameRoot $script:TsaPath.Text
            $versions = @(Get-TankSessionClientVersions $game)
            $detection = Get-TankSessionActiveClient $game $versions
        } catch { $game = ''; $detection.Message = $_.Exception.Message }
    }
    if ($game -eq $previous -and ($versions -join ',') -ceq $script:TsaFolders -and
            $detection.State -eq $script:TsaDetection.State -and -not $PreferredClient) { $PreferredClient = $script:TsaVersion.Text }
    $script:TsaDetection = $detection
    $script:TsaListedGame = $game
    $script:TsaFolders = $versions -join ','
    $picked = Select-TankSessionClient $detection $versions $game $script:TsaPreferences $PreferredClient
    $script:TsaChangingGame = $true
    try {
        $script:TsaVersion.Items.Clear()
        foreach ($version in $versions) { $null = $script:TsaVersion.Items.Add($version) }
        if ($picked) { $script:TsaVersion.SelectedItem = $picked }
    } finally { $script:TsaChangingGame = $false }
    Refresh-TsaClientStatus
    if ($game -and $versions.Count -eq 0) { $script:TsaDependency.Text = 'В папке mods нет каталогов версий клиента.' }
    Refresh-TsaBackups
    if ($game) {
        Save-TsaPreferences
        if ($script:TsaShown -and $game -ne $previous) { Start-TsaWorker Backup }
    }
}

function Start-TsaWorker([ValidateSet('TankSession','OpenWG','Backup')]$Kind) {
    if ($SmokeTest -or ($Kind -eq 'Backup' -and (-not $script:TsaListedGame -or -not $script:TsaBackupDays.Value))) { return }
    $key = switch ($Kind) {
        TankSession { [string]$script:TsaPreview.Checked }
        Backup { $script:TsaListedGame + '|' + $script:TsaBackupDays.Value }
        OpenWG { 'release' }
    }
    if ($script:TsaWorkers.ContainsKey($Kind)) {
        $script:TsaWorkers[$Kind].Repeat = ($key -cne $script:TsaWorkers[$Kind].Key)
        return
    }
    $task = [PowerShell]::Create()
    try {
        $worker = {
            param($File, $Kind, $CurrentVersion, $Preview, $Game, $Days)
            $ErrorActionPreference = 'Stop'
            . $File
            switch ($Kind) {
                TankSession { Get-TankSessionUpdate $CurrentVersion $Preview }
                OpenWG { Get-TankSessionOpenWGRelease }
                Backup { Invoke-TankSessionScheduledBackup $Game $Days }
            }
        }
        $null = $task.AddScript($worker.ToString())
        $null = $task.AddArgument((Join-Path $PSScriptRoot 'Manage-TankSession.ps1')).AddArgument($Kind)
        $null = $task.AddArgument($script:TsaBundle.version).AddArgument($script:TsaPreview.Checked)
        $null = $task.AddArgument($script:TsaListedGame).AddArgument([int]$script:TsaBackupDays.Value)
        $script:TsaWorkers[$Kind] = [PSCustomObject]@{ Pipe = $task; Handle = $task.BeginInvoke(); Key = $key; Repeat = $false }
    } catch { $task.Dispose(); Write-TsaStatus ($Kind + ' — ' + $_.Exception.Message) }
}

function Receive-TsaWorkers {
    if ($script:TsaBusy) { return }
    foreach ($kind in @($script:TsaWorkers.Keys)) {
        $job = $script:TsaWorkers[$kind]
        if (-not $job.Handle.IsCompleted) { continue }
        try {
            $items = @($job.Pipe.EndInvoke($job.Handle))
            if ($items.Count -ne 1) { throw 'Сервис не вернул результат проверки.' }
            if ($kind -eq 'TankSession') {
                if ($job.Key -ceq [string]$script:TsaPreview.Checked) {
                    $result = $items[-1]
                    $script:TsaAvailable = $result.Available
                    $script:TsaUpdateButton.Enabled = [bool]$result.Available
                    $script:TsaReleaseUrl = $result.Url
                    Write-TsaStatus $(if ($result.Available) { 'Доступна версия TankSession ' + $result.Available + '. Нажмите «Скачать и обновить».' } else { 'TankSession: более новой версии в выбранном канале нет.' })
                }
            } elseif ($kind -eq 'OpenWG' -or $job.Key -ceq ($script:TsaListedGame + '|' + $script:TsaBackupDays.Value)) {
                Write-TsaStatus $items[-1].Message
            }
        } catch { Write-TsaStatus ($kind + ' — ' + $_.Exception.Message) }
        finally { $job.Pipe.Dispose(); $script:TsaWorkers.Remove($kind) }
        if ($job.Repeat) { Start-TsaWorker $kind }
    }
}

function Start-TsaChecks {
    $script:TsaAvailable = $null
    $script:TsaUpdateButton.Enabled = $false
    Write-TsaStatus 'Проверяю выпуски TankSession и OpenWG в фоне…'
    Start-TsaWorker TankSession
    Start-TsaWorker OpenWG
}

function Invoke-TsaPreparation {
    $game = Get-TankSessionGameRoot $script:TsaPath.Text
    $client = $script:TsaVersion.Text
    $remote = $script:TsaAvailable
    $plan = Get-TankSessionPreparation $game $client $script:TsaBundle $remote $script:TsaPrepareF8.Checked
    if (-not $plan.Steps.Count) { Write-TsaStatus $plan.Diagnosis.Message; return }
    $lines = @("Игра: $game", "Клиент: $client") + @($plan.Steps)
    if ($script:TsaPrepareF8.Checked -and -not ($plan.Loader -or $plan.Diagnosis.Gameface.Verified)) { $lines += $plan.Diagnosis.Gameface.Message }
    if ([Windows.Forms.MessageBox]::Show($script:TsaForm, ($lines -join [Environment]::NewLine), 'Подготовить клиент?', 'YesNo', 'Question') -ne 'Yes') { return }
    $progressAction = (Get-Item Function:Update-TsaDownloadProgress).ScriptBlock
    if ($plan.Install) {
        if ($remote) {
            $result = Install-TankSessionUpdate $PSScriptRoot $ManagerRoot $game $client $remote $script:TsaPreview.Checked $progressAction $plan.ClientSelection
            $script:TsaRestart = [PSCustomObject]@{ Restart = $true; Version = $result.Version; Game = $game; Client = $client; IncludePreview = $script:TsaPreview.Checked }
        } else {
            $before = {
                param($manifest, $destination, $state)
                $null = Get-TankSessionClientSelection $state.Game $state.Client $state.Selection
                Assert-TankSessionNoDowngrade $manifest $destination $true
            }
            $context = @{ Game = $game; Client = $client; Selection = $plan.ClientSelection }
            $result = Install-TankSessionBundle $PSScriptRoot $game $client $false $before $null $context
        }
        Write-TsaStatus ('Установлена версия ' + $result.Version + '.')
        if ($result.HistoryBackup) { Write-TsaStatus ('Копия данных: ' + $result.HistoryBackup) }
        if ($result.Backup) { Write-TsaStatus ('Прежний пакет: ' + $result.Backup) }
    }
    try {
        if ($plan.Loader) { Write-TsaStatus (Install-TankSessionOpenWG $game $client $progressAction $plan.ClientSelection).Message }
        if ($plan.Enable) { Write-TsaStatus (Enable-TankSessionF8 $game $client $plan.ClientSelection).Message }
    } catch {
        if ($script:TsaRestart) {
            $null = [Windows.Forms.MessageBox]::Show($script:TsaForm, ('TankSession обновлён. Подготовка F8 остановлена: ' + $_.Exception.Message), 'Подготовка клиента', 'OK', 'Warning')
        }
        throw
    }
    if ($script:TsaPrepareF8.Checked -and -not $script:TsaRestart) { Write-TsaStatus (Get-TankSessionF8Diagnosis $game $client $script:TsaBundle).Message }
}

Add-TsaLabel ('TankSession Analytics ' + $script:TsaBundle.version) $true
Add-TsaLabel ('Клиент: ' + (@($script:TsaBundle.client_versions) -join ', ') +
    '. ' + $(if ($script:TsaBundle.native_validation -eq 'verified') { 'Игровая проверка записана.' } else { 'Предварительный выпуск: проверка этого пакета в игре ещё не завершена.' }) +
    ' Закройте игру и просмотр истории перед изменениями.')

$row = New-TsaRow
$script:TsaPath = New-Object Windows.Forms.ComboBox
$script:TsaPath.Text = $(if ($SelectedGame) { $SelectedGame } else { $script:TsaPreferences.Game })
$script:TsaPath.Width = 400; $script:TsaPath.AccessibleName = 'Папка игры'
Set-TsaHint $script:TsaPath 'Выберите или введите путь к папке игры. Здесь должна быть папка mods.'
$row.Controls.Add($script:TsaPath)
Add-TsaButton $row 'Выбрать папку…' 'Выберите папку, где находятся mods и файл Tanki.exe или WorldOfTanks.exe.' {
    $dialog = New-Object Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Папка игры, содержащая mods и WorldOfTanks.exe / Tanki.exe'
    if ($dialog.ShowDialog($script:TsaForm) -eq 'OK') { $script:TsaPath.Text = $dialog.SelectedPath; Refresh-TsaGame }
    $dialog.Dispose()
}
Add-TsaButton $row 'Найти игру' 'Поищет игру на компьютере. Если найдётся несколько копий, выберите нужную из списка слева.' {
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
Set-TsaHint $script:TsaVersion 'Выберите версию игры, которую запускаете. Именно для неё менеджер установит мод.'
$row.Controls.Add($script:TsaVersion)
Add-TsaButton $row 'Проверить' 'Проверит файлы мода и папку выбранной версии игры. Установка не начнётся.' {
    Invoke-TsaAction {
        $result = Install-TankSessionBundle $PSScriptRoot $script:TsaPath.Text $script:TsaVersion.Text $true
        Write-TsaStatus ('Пакет, контрольные суммы и папка клиента проверены. ' + $result.Gameface.Message)
    }
}
$script:TsaPrepareF8 = New-Object Windows.Forms.CheckBox
$script:TsaPrepareF8.AutoSize = $true; $script:TsaPrepareF8.Text = 'Подготовить F8'; $script:TsaPrepareF8.Checked = $true
Set-TsaHint $script:TsaPrepareF8 'Если поставить галочку, менеджер предложит подготовить окно статистики. При необходимости он установит OpenWG и включит F8.'
$row.Controls.Add($script:TsaPrepareF8)
Add-TsaButton $row 'Подготовить / обновить' 'Покажет, что нужно установить или обновить. Изменения начнутся только после вашего подтверждения.' { Invoke-TsaAction { Invoke-TsaPreparation } }
Add-TsaButton $row 'Диагностика F8' 'Поможет понять, почему в ангаре не открывается статистика. Результаты проверки мода, OpenWG и настроек появятся в журнале операций.' {
    Invoke-TsaAction { Write-TsaStatus (Get-TankSessionF8Diagnosis $script:TsaPath.Text $script:TsaVersion.Text $script:TsaBundle).Message }
}
Add-TsaButton $row 'Удалить мод' 'После подтверждения удалит TankSession из выбранной версии игры. История боёв, настройки и резервные копии сохранятся.' {
    if ([Windows.Forms.MessageBox]::Show($script:TsaForm, 'Удалить пакеты TankSession из выбранной версии игры? История, настройки и резервные копии сохранятся.', 'Удаление мода', 'YesNo', 'Question') -ne 'Yes') { return }
    Invoke-TsaAction {
        $result = Set-TankSessionPackages $PSScriptRoot $script:TsaPath.Text $script:TsaVersion.Text
        Write-TsaStatus ('Удалены пакеты: ' + $result.Count + '. Копия: ' + $result.Backup)
    }
}

Add-TsaButton $row 'Релизы OpenWG' 'Откроет в браузере страницу версий OpenWG. Этот загрузчик нужен для окна статистики по F8.' { Start-Process 'https://gitlab.com/openwg/wot.gameface/-/releases' }
$script:TsaDependency = New-Object Windows.Forms.Label
$script:TsaDependency.AutoSize = $true
$script:TsaDependency.MaximumSize = New-Object Drawing.Size 700, 0
$script:TsaDependency.AccessibleName = 'Состояние Gameface'
$layout.Controls.Add($script:TsaDependency)

$row = New-TsaRow
$script:TsaBackups = New-Object Windows.Forms.ComboBox
$script:TsaBackups.Width = 550; $script:TsaBackups.DropDownStyle = 'DropDownList'
$script:TsaBackups.AccessibleName = 'Резервные копии пакетов'
Set-TsaHint $script:TsaBackups 'Выберите сохранённую версию мода для возврата. Для восстановления истории из ZIP нажмите «Импортировать снимок…».'
$row.Controls.Add($script:TsaBackups)
Add-TsaButton $row 'Вернуть пакет' 'Заменит мод версией из выбранной копии. Текущий пакет сохранится отдельно, история боёв останется прежней.' {
    Invoke-TsaAction {
        if ($script:TsaBackups.SelectedIndex -lt 0) { throw 'Выберите резервную копию пакета.' }
        $result = Set-TankSessionPackages $PSScriptRoot $script:TsaPath.Text $script:TsaVersion.Text $script:TsaBackups.Text
        Write-TsaStatus ('Предыдущий пакет восстановлен. Заменённый пакет сохранён: ' + $result.Backup)
    }
}
$script:TsaPath.Add_SelectedIndexChanged({ Refresh-TsaGame })
$script:TsaPath.Add_Validated({ Refresh-TsaGame })
$script:TsaVersion.Add_SelectedIndexChanged({
    if (-not $script:TsaChangingGame) { Refresh-TsaClientStatus; Refresh-TsaBackups; Save-TsaPreferences }
})

Add-TsaLabel 'История всех локальных аккаунтов и настройки: экспорт создаёт ZIP-снимок. Импорт заменяет файлы из снимка, предварительно сохраняя текущие данные. Архив содержит локальные ID; храните его как личный файл.'
$row = New-TsaRow
Add-TsaButton $row 'Экспорт / резервная копия…' 'Создаст ZIP с историей и настройками всех аккаунтов в этой игре. Архив можно перенести на другой компьютер.' {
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
Add-TsaButton $row 'Импортировать снимок…' 'Сначала сохранит копию, затем заменит историю и настройки данными из ZIP. Бои из двух журналов не объединяются.' {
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
Add-TsaButton $row 'Обновить список копий' 'Заново найдёт копии мода для выбранной версии игры. Вы сможете выбрать одну из них рядом с кнопкой «Вернуть пакет».' { Invoke-TsaAction { Write-TsaStatus 'Список копий обновлён.' } }

$row = New-TsaRow
foreach ($field in @('BackupDays', 'Retain')) {
    $label = New-Object Windows.Forms.Label
    $label.AutoSize = $true
    $label.Text = if ($field -eq 'BackupDays') { 'Автокопия при открытии, каждые N дней (0 — выкл.)' } else { 'Копий оставить' }
    $row.Controls.Add($label)
    $number = New-Object Windows.Forms.NumericUpDown
    $number.Width = 55
    $number.AccessibleName = $label.Text
    if ($field -eq 'BackupDays') { $number.Maximum = 365; $script:TsaBackupDays = $number }
    else { $number.Minimum = 1; $number.Maximum = 100; $script:TsaRetain = $number }
    $number.Value = $script:TsaPreferences.$field
    $hint = if ($field -eq 'BackupDays') {
        'При открытии менеджера копия создаётся, если прошло указанное число дней. Укажите 0, чтобы отключить автокопии.'
    } else {
        'Столько последних автокопий останется после очистки. Изменение числа само по себе ничего не удаляет.'
    }
    Set-TsaHint $number $hint
    Set-TsaHint $label $hint
    $row.Controls.Add($number)
}
$script:TsaBackupDays.Add_ValueChanged({ Save-TsaPreferences })
$script:TsaRetain.Add_ValueChanged({ Save-TsaPreferences })
Add-TsaButton $row 'Очистить старые автокопии…' 'Покажет, какие автокопии можно удалить. Вы сможете проверить список и отменить удаление.' {
    Invoke-TsaAction {
        $game = Get-TankSessionGameRoot $script:TsaPath.Text
        $keep = [int]$script:TsaRetain.Value
        $paths = @(Get-TankSessionPruneCandidates $game $keep)
        if (-not $paths.Count) { Write-TsaStatus 'Старых автокопий для очистки нет.'; return }
        $preview = ('Будут удалены старые автокопии (' + $paths.Count + '):' + [Environment]::NewLine + ($paths -join [Environment]::NewLine))
        Write-TsaStatus $preview
        if ([Windows.Forms.MessageBox]::Show($script:TsaForm, $preview, 'Очистить старые автокопии?', 'YesNo', 'Warning') -eq 'Yes') {
            Remove-TankSessionPruneCandidates $game $keep $paths
            Write-TsaStatus ('Удалено автокопий: ' + $paths.Count + '.')
        }
    }
}
Add-TsaButton $row 'Ярлык на рабочем столе' 'Создаст ярлык для запуска менеджера. После обновления этот же ярлык откроет новую версию.' {
    Invoke-TsaAction { Write-TsaStatus ('Ярлык менеджера: ' + (New-TankSessionDesktopShortcut $ManagerRoot)) }
}

$row = New-TsaRow
$script:TsaPreview = New-Object Windows.Forms.CheckBox
$script:TsaPreview.Text = 'Учитывать предварительные версии'; $script:TsaPreview.AutoSize = $true
$script:TsaPreview.Checked = $(if ($null -ne $IncludePreview) { [bool]$IncludePreview } elseif ($null -ne $script:TsaPreferences.IncludePreview) { $script:TsaPreferences.IncludePreview } else { $script:TsaBundle.channel -eq 'prerelease' })
$script:TsaPreview.Add_CheckedChanged({
    $script:TsaAvailable = $null
    if ($null -ne $script:TsaUpdateButton) { $script:TsaUpdateButton.Enabled = $false }
    Save-TsaPreferences
    if ($script:TsaAutoCheck.Checked) { Start-TsaChecks }
})
Set-TsaHint $script:TsaPreview 'Включает в поиск тестовые версии мода с пометкой RC. Снимите галочку, чтобы видеть только стабильные выпуски.'
$row.Controls.Add($script:TsaPreview)
$script:TsaAutoCheck = New-Object Windows.Forms.CheckBox
$script:TsaAutoCheck.AutoSize = $true; $script:TsaAutoCheck.Text = 'Проверять при открытии'
$script:TsaAutoCheck.Checked = $script:TsaPreferences.AutoCheck
$script:TsaAutoCheck.Add_CheckedChanged({ Save-TsaPreferences; if ($script:TsaAutoCheck.Checked) { Start-TsaChecks } })
Set-TsaHint $script:TsaAutoCheck 'При запуске менеджер проверит, есть ли обновления. Вы сами решите, когда их установить.'
$row.Controls.Add($script:TsaAutoCheck)
Add-TsaButton $row 'Проверить обновления' 'Поищет новые версии TankSession и OpenWG в интернете. Установка начнётся только по вашему запросу.' { Start-TsaChecks }
Add-TsaButton $row 'Скачать и обновить' 'После подтверждения скачает и установит обновление мода. Менеджер тоже обновится и перезапустится.' { Invoke-TsaAction { Invoke-TsaPreparation } }
$script:TsaUpdateButton = $script:TsaButtons[-1]
$script:TsaUpdateButton.Enabled = $false
# Disabled WinForms buttons pass mouse movement to their parent row.
$row.Add_MouseMove({
    $button = $script:TsaUpdateButton
    $hint = if (-not $button.Enabled -and $button.Bounds.Contains($_.Location)) {
        'Нажмите «Проверить обновления». Если есть новая версия мода, кнопка станет доступна.'
    } else { '' }
    if ($script:TsaHints.GetToolTip($this) -ne $hint) { $script:TsaHints.SetToolTip($this, $hint) }
})
$row.Add_MouseLeave({ $script:TsaHints.SetToolTip($this, '') })
Add-TsaButton $row 'Страница выпуска' 'Откроет страницу TankSession на GitHub в браузере. Там можно прочитать об изменениях и скачать файлы вручную.' { Start-Process $script:TsaReleaseUrl }

# A sibling of the scrolling settings panel. WinForms docks it before the Fill control.
$script:TsaLogPane = New-Object Windows.Forms.TableLayoutPanel
$script:TsaLogPane.BackColor = [Drawing.SystemColors]::Window
$script:TsaLogPane.Padding = New-Object Windows.Forms.Padding 16
$script:TsaLogPane.ColumnCount = 1
$script:TsaLogPane.RowCount = 3
$null = $script:TsaLogPane.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle 'Percent', 100))
$null = $script:TsaLogPane.RowStyles.Add((New-Object Windows.Forms.RowStyle 'AutoSize'))
$null = $script:TsaLogPane.RowStyles.Add((New-Object Windows.Forms.RowStyle 'AutoSize'))
$null = $script:TsaLogPane.RowStyles.Add((New-Object Windows.Forms.RowStyle 'Percent', 100))
$logTitle = New-Object Windows.Forms.Label
$logTitle.Text = 'Журнал операций'
$logTitle.Font = New-Object Drawing.Font 'Segoe UI', 12, ([Drawing.FontStyle]::Bold)
$logTitle.AutoSize = $true
$logTitle.Margin = New-Object Windows.Forms.Padding 0, 0, 0, 4
$script:TsaLogPane.Controls.Add($logTitle, 0, 0)
$script:TsaProgress = New-Object Windows.Forms.Label
$script:TsaProgress.AutoSize = $true; $script:TsaProgress.Text = 'Готов к работе'
$script:TsaProgress.Margin = New-Object Windows.Forms.Padding 0, 0, 0, 8
$script:TsaLogPane.Controls.Add($script:TsaProgress, 0, 1)
function Update-TsaDownloadProgress([string]$Stage, [long]$Done, [long]$Total) {
    $script:TsaProgress.Text = $Stage + $(if ($Total -gt 0) { ' — ' + [Math]::Floor(100 * $Done / $Total) + '%' } else { '…' })
    if ($Stage -cne $script:TsaProgressText) { Write-TsaStatus ($Stage + '…'); $script:TsaProgressText = $Stage }
    [Windows.Forms.Application]::DoEvents()
}

$script:TsaStatus = New-Object Windows.Forms.TextBox
$script:TsaStatus.Multiline = $true; $script:TsaStatus.ReadOnly = $true
$script:TsaStatus.ScrollBars = 'Vertical'; $script:TsaStatus.Dock = 'Fill'
$script:TsaStatus.WordWrap = $true
$script:TsaStatus.BackColor = [Drawing.SystemColors]::Window
$script:TsaStatus.BorderStyle = 'FixedSingle'
$script:TsaStatus.Margin = New-Object Windows.Forms.Padding 0
$script:TsaStatus.AccessibleName = 'Результаты операций'
$script:TsaLogPane.Controls.Add($script:TsaStatus, 0, 2)

function Update-TsaLogLayout {
    $form = $script:TsaForm
    $pane = $script:TsaLogPane
    $grip = $script:TsaLogGrip
    if ($form.WindowState -eq 'Minimized' -or $form.Disposing) { return }
    $size = $form.ClientSize
    $scale = $form.CurrentAutoScaleDimensions.Width / 96.0
    $side = $size.Width -ge 1100 * $scale
    $form.SuspendLayout()
    try {
        if ($side) {
            # A temporary clamp on smaller screens must not overwrite the preferred width.
            $width = $script:TsaPreferences.LogWidth * $scale
            if ($width -le 0) { $width = [Math]::Min(500 * $scale, $size.Width * 0.33) }
            $limit = [Math]::Min($size.Width - 780 * $scale, $size.Width * 0.55)
            $pane.Dock = 'Right'
            $pane.Width = [int][Math]::Min($limit, [Math]::Max(320 * $scale, $width))
        } else {
            $pane.Dock = 'Bottom'
            $pane.Height = [int][Math]::Min($size.Height * 0.45, [Math]::Max(218 * $scale, $size.Height * 0.30))
        }
    } finally { $form.ResumeLayout($true) }
    # Overlay the pane's padding so the grip takes no space from either scroll area.
    $grip.Visible = $side
    if ($side) { $grip.SetBounds($pane.Left, $pane.Top, $pane.Padding.Left, $pane.Height) }
}

function Set-TsaLogWidth([int]$Pixels) {
    if ($script:TsaLogPane.Dock -ne 'Right') { return }
    $scale = $script:TsaForm.CurrentAutoScaleDimensions.Width / 96.0
    $script:TsaPreferences.LogWidth = [Math]::Max(1, [int]($Pixels / $scale))
    Update-TsaLogLayout
    $script:TsaPreferences.LogWidth = [int]($script:TsaLogPane.Width / $scale)
}

function Restore-TsaWindowSize {
    $prefs = $script:TsaPreferences
    $form = $script:TsaForm
    $scale = $form.CurrentAutoScaleDimensions.Width / 96.0
    if ($prefs.WindowWidth -gt 0 -and $prefs.WindowHeight -gt 0) {
        $area = [Windows.Forms.Screen]::FromPoint([Windows.Forms.Cursor]::Position).WorkingArea
        $width = [Math]::Min($area.Width, [int]($prefs.WindowWidth * $scale))
        $height = [Math]::Min($area.Height, [int]($prefs.WindowHeight * $scale))
        $form.Size = New-Object Drawing.Size $width, $height
    }
    if ($prefs.Maximized) { $form.WindowState = 'Maximized' }
}

function Save-TsaWindowSize {
    $form = $script:TsaForm
    $prefs = $script:TsaPreferences
    $scale = $form.CurrentAutoScaleDimensions.Width / 96.0
    $normal = if ($form.WindowState -eq 'Normal') { $form.Size } else { $form.RestoreBounds.Size }
    if ($normal.Width -gt 0 -and $normal.Height -gt 0) {
        $prefs.WindowWidth = [int]($normal.Width / $scale)
        $prefs.WindowHeight = [int]($normal.Height / $scale)
    }
    if ($form.WindowState -ne 'Minimized') { $prefs.Maximized = $form.WindowState -eq 'Maximized' }
    Save-TsaPreferences
}

$script:TsaLogGrip = New-Object Windows.Forms.Button
$script:TsaLogGrip.Tag = 'LogGrip'
$script:TsaLogGrip.Text = '⋮'
$script:TsaLogGrip.FlatStyle = 'Flat'
$script:TsaLogGrip.FlatAppearance.BorderSize = 0
$script:TsaLogGrip.Cursor = [Windows.Forms.Cursors]::VSplit
$script:TsaLogGrip.AccessibleName = 'Ширина журнала'
$script:TsaLogGrip.AccessibleRole = 'Grip'
Set-TsaHint $script:TsaLogGrip 'Перетащите границу или нажимайте стрелки влево и вправо. Home вернёт автоматическую ширину.'
$script:TsaLogDrag = $null
$script:TsaLogGrip.Add_MouseDown({
    if ($_.Button -eq 'Left') { $script:TsaLogDrag = $_.X; $this.Capture = $true }
})
$script:TsaLogGrip.Add_MouseMove({
    if ($null -ne $script:TsaLogDrag -and $this.Capture -and $_.Button -eq 'Left') {
        Set-TsaLogWidth ($script:TsaLogPane.Width + $script:TsaLogDrag - $_.X)
    }
})
$script:TsaLogGrip.Add_MouseCaptureChanged({ if (-not $this.Capture) { $script:TsaLogDrag = $null } })
$script:TsaLogGrip.Add_PreviewKeyDown({
    if ($_.KeyCode.ToString() -in @('Left', 'Right', 'Home')) { $_.IsInputKey = $true }
})
$script:TsaLogGrip.Add_KeyDown({
    $key = $_
    $step = [int](16 * $script:TsaForm.CurrentAutoScaleDimensions.Width / 96.0)
    switch ($key.KeyCode.ToString()) {
        'Left'  { Set-TsaLogWidth ($script:TsaLogPane.Width + $step) }
        'Right' { Set-TsaLogWidth ($script:TsaLogPane.Width - $step) }
        'Home'  { $script:TsaPreferences.LogWidth = 0; Update-TsaLogLayout }
        default { return }
    }
    $key.SuppressKeyPress = $true
})
$script:TsaForm.Controls.Add($script:TsaLogGrip)
$script:TsaForm.Controls.Add($script:TsaLogPane)
$script:TsaLogGrip.BringToFront()
$script:TsaForm.Add_FormClosing({ if (-not $_.Cancel -and -not $SmokeTest) { Save-TsaWindowSize } })
Restore-TsaWindowSize
$script:TsaForm.Add_ClientSizeChanged({ Update-TsaLogLayout })
Update-TsaLogLayout
Write-TsaStatus '«Подготовить / обновить» покажет изменения для выбранного клиента и запросит подтверждение. «Диагностика F8» покажет пакет, загрузчик, настройки и результат последнего запуска игры.'
if (-not $script:TsaPath.Text -and -not $SmokeTest) {
    $found = @(Find-TankSessionGames)
    foreach ($path in $found) { $null = $script:TsaPath.Items.Add($path) }
    if ($found.Count -eq 1) { $script:TsaPath.Text = $found[0] }
    elseif ($found.Count -gt 1) { Write-TsaStatus 'Найдено несколько установок. Выберите игру из списка.' }
}
Refresh-TsaGame $SelectedClient
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 300
$timer.Add_Tick({ Receive-TsaWorkers })
$script:TsaForm.Add_Activated({ if ($script:TsaShown -and -not $script:TsaBusy) { Refresh-TsaClientStatus } })
$script:TsaForm.Add_Shown({
    $script:TsaShown = $true
    $script:TsaStatus.ScrollToCaret()
    $timer.Start()
    if ($script:TsaAutoCheck.Checked) { Start-TsaChecks }
    Start-TsaWorker Backup
})
if ($StartupNotice) { Write-TsaStatus $StartupNotice }

if ($SmokeTest) {
    [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
    $buttonHints = @{}
    foreach ($button in $script:TsaButtons) {
        $buttonHints[$button.Text] = $script:TsaHints.GetToolTip($button)
    }
    [PSCustomObject]@{ Title = $script:TsaForm.Text; Buttons = $script:TsaButtons.Count; ButtonHints = $buttonHints; Client = $script:TsaVersion.Text; Version = $script:TsaBundle.version; Game = $script:TsaPath.Text; ManagerRoot = $ManagerRoot; IncludePreview = $script:TsaPreview.Checked; ClientStatus = $script:TsaDependency.Text; Detection = $script:TsaDetection.State; AutoCheck = $script:TsaAutoCheck.Checked; BackupDays = $script:TsaBackupDays.Value; Retain = $script:TsaRetain.Value; Status = 'constructed' } | ConvertTo-Json -Compress
} else { $null = $script:TsaForm.ShowDialog() }
$timer.Dispose()
foreach ($job in $script:TsaWorkers.Values) {
    # Allow an in-flight snapshot to finish; network requests can be cancelled.
    if ($job -ne $script:TsaWorkers['Backup']) { $null = $job.Pipe.BeginStop($null, $null) }
    try { $null = $job.Pipe.EndInvoke($job.Handle) } catch { } finally { $job.Pipe.Dispose() }
}
$script:TsaHints.Dispose()
$script:TsaForm.Dispose()
if ($null -ne $script:TsaRestart) { $script:TsaRestart }
