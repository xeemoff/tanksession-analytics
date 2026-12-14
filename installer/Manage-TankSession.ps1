#requires -Version 5.1
# Commands used by both the graphical manager and Windows CI.
. (Join-Path $PSScriptRoot 'Install-TankSession.ps1')

function Get-TankSessionIconBytes {
    # The release packager embeds the ICO to preserve the v1 updater's fixed file list.
    $encoded = '@TSA_MANAGER_ICON@'
    if ($encoded.StartsWith('@')) {
        return ,([IO.File]::ReadAllBytes((Join-Path $PSScriptRoot 'TankSession.ico')))
    }
    return ,([Convert]::FromBase64String($encoded))
}

function Find-TankSessionGames([string[]]$Candidates = @()) {
    $paths = @($Candidates)
    if ($paths.Count -eq 0) {
        foreach ($drive in @(Get-PSDrive -PSProvider FileSystem)) {
            if ($drive.Root -notmatch '^[A-Za-z]:\\$') { continue }
            foreach ($relative in @('Games\Tanki', 'Games\Mir_tankov', 'Games\World_of_Tanks', 'Tanki', 'Lesta\Mir_Tankov')) {
                $paths += Join-Path $drive.Root $relative
            }
        }
        # Read only bounded uninstall metadata; no recursive disk or registry scan.
        foreach ($key in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
                           'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
                           'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
            foreach ($entry in @(Get-ItemProperty $key -ErrorAction SilentlyContinue)) {
                $properties = $entry.PSObject.Properties
                if ($properties['DisplayName'] -and $properties['InstallLocation'] -and
                    $entry.DisplayName -match 'Мир танков|Mir Tankov|World of Tanks|Tanki') { $paths += $entry.InstallLocation }
            }
        }
    }
    $found = @{}
    foreach ($path in $paths) {
        if ([string]::IsNullOrWhiteSpace($path) -or -not (Test-Path -LiteralPath $path -PathType Container)) { continue }
        try {
            $root = Get-TankSessionGameRoot $path
            $found[$root] = $root
        } catch { continue }
    }
    return @($found.Values | Sort-Object)
}

function Get-TankSessionClientVersions([string]$GameRoot) {
    $mods = Join-Path (Get-TankSessionGameRoot $GameRoot) 'mods'
    Get-ChildItem -LiteralPath $mods -Directory | Where-Object {
        $parsed = $null
        $_.Name -cmatch '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' -and
            [Version]::TryParse($_.Name, [ref]$parsed) -and ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0
    } | Sort-Object { [Version]$_.Name } -Descending | Select-Object -ExpandProperty Name
}

function Get-TankSessionActiveClient([string]$GameRoot, [string[]]$Versions) {
    $game = Get-TankSessionGameRoot $GameRoot
    $declared = @()
    $versionPattern = '([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)'
    foreach ($name in @('paths.xml', 'version.xml')) {
        $file = Join-Path $game $name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { continue }
        try {
            Assert-TankSessionRegularPath $file
            $settings = New-Object Xml.XmlReaderSettings
            $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
            $settings.XmlResolver = $null
            $settings.MaxCharactersInDocument = 2097152
            $settings.CloseInput = $true
            $stream = [IO.File]::OpenRead($file)
            try { $reader = [Xml.XmlReader]::Create($stream, $settings) } catch { $stream.Dispose(); throw }
            try {
                $xml = New-Object Xml.XmlDocument
                $xml.XmlResolver = $null
                $xml.Load($reader)
            } finally { $reader.Dispose() }
            if ($name -eq 'paths.xml') {
                foreach ($node in $xml.SelectNodes('//*[local-name()="Path" or local-name()="path"][not(*)]')) {
                    $entry = $node.get_InnerText().Trim().Replace('\', '/')
                    if ($entry -match ('^(?:\./)?(?:res_mods|mods)/' + $versionPattern + '/?$')) { $declared += $Matches[1] }
                }
            } else {
                foreach ($node in $xml.SelectNodes('/version[not(*)] | /*/version[not(*)]')) {
                    if ($node.get_InnerText().Trim() -match ('^(?:v\.?\s*)?' + $versionPattern + '(?:\s*#\s*[0-9]+)?$')) { $declared += $Matches[1] }
                }
            }
        } catch {
            return [PSCustomObject]@{ State = 'unreadable'; Version = ''; Message = "Не удалось прочитать $name. Выберите версию клиента вручную." }
        }
    }
    $unique = @($declared | Sort-Object -Unique)
    if ($unique.Count -gt 1) {
        return [PSCustomObject]@{ State = 'conflict'; Version = ''; Message = 'В файлах игры указаны разные версии клиента. Уточните версию в игре и выберите её вручную.' }
    }
    if ($unique.Count -eq 1) {
        if ($Versions -ccontains $unique[0]) {
            return [PSCustomObject]@{ State = 'detected'; Version = $unique[0]; Message = ('Файлы игры указывают на клиент ' + $unique[0] + '.') }
        }
        return [PSCustomObject]@{ State = 'absent'; Version = ''; Message = ('В файлах игры указан клиент ' + $unique[0] + ', но его папка mods отсутствует. Проверьте установку игры.') }
    }
    $message = if ($Versions.Count -gt 1) { 'В папке mods несколько версий. Выберите версию из игры.' } else { 'Выберите версию клиента из игры.' }
    return [PSCustomObject]@{ State = 'unknown'; Version = ''; Message = $message }
}

function Read-TankSessionPreferences {
    $prefs = [ordered]@{
        Game = ''; Client = ''; Folders = ''; IncludePreview = $null; AutoCheck = $true; BackupDays = 7; Retain = 5
        DarkMode = $false; WindowWidth = 0; WindowHeight = 0; LogWidth = 0; Maximized = $false
    }
    try {
        $file = Join-Path (Join-Path $env:LOCALAPPDATA 'TankSession Analytics') 'manager-preferences.json'
        if ([IO.File]::Exists($file)) {
            Assert-TankSessionRegularPath $file
            if ((Get-Item -LiteralPath $file).Length -gt 32768) { throw 'Некорректный размер настроек.' }
            $saved = [IO.File]::ReadAllText($file) | ConvertFrom-Json
            foreach ($key in @('Game', 'Client', 'Folders')) { if ($saved.PSObject.Properties[$key] -and $saved.$key -is [string]) { $prefs[$key] = $saved.$key } }
            foreach ($key in @('IncludePreview', 'AutoCheck', 'DarkMode', 'Maximized')) {
                if ($saved.PSObject.Properties[$key] -and $saved.$key -is [bool]) { $prefs[$key] = $saved.$key }
            }
            foreach ($key in @('WindowWidth', 'WindowHeight', 'LogWidth')) {
                if ($saved.PSObject.Properties[$key] -and ($saved.$key -is [int] -or $saved.$key -is [long]) -and
                        $saved.$key -gt 0 -and $saved.$key -le 32768) {
                    $prefs[$key] = [int]$saved.$key
                }
            }
            foreach ($key in @('BackupDays', 'Retain')) {
                if ($saved.PSObject.Properties[$key] -and ($saved.$key -is [int] -or $saved.$key -is [long])) {
                    $n = $saved.$key
                    if (($key -eq 'BackupDays' -and $n -ge 0 -and $n -le 365) -or ($key -eq 'Retain' -and $n -ge 1 -and $n -le 100)) { $prefs[$key] = [int]$n }
                }
            }
        }
    } catch { }
    if ($prefs.Game) {
        try { $prefs.Game = Get-TankSessionGameRoot $prefs.Game }
        catch { $prefs.Game = ''; $prefs.Client = ''; $prefs.Folders = '' }
    }
    if (-not $prefs.Game) { $prefs.Game = Read-TankSessionSavedGame }
    return [PSCustomObject]$prefs
}

function Select-TankSessionClient($Detected, [string[]]$Versions, [string]$Game, $Preferences, [string]$Explicit = '') {
    if ($Detected.Version) { return $Detected.Version }
    if ($Explicit -and $Versions -ccontains $Explicit) { return $Explicit }
    if ($Detected.State -eq 'unknown' -and $Game -eq $Preferences.Game -and
            ($Versions -join ',') -ceq $Preferences.Folders -and $Versions -ccontains $Preferences.Client) { return $Preferences.Client }
    return ''
}

function Get-TankSessionClientSelection([string]$GameRoot, [string]$ClientVersion, [string]$ExpectedSignature = '') {
    $folders = @(Get-TankSessionClientVersions $GameRoot)
    $active = Get-TankSessionActiveClient $GameRoot $folders
    if ($active.State -eq 'absent' -or ($active.Version -and $active.Version -cne $ClientVersion)) { throw $active.Message }
    if ($folders -cnotcontains $ClientVersion) { throw 'Выберите существующую папку версии клиента.' }
    $signature = @($active.State, $active.Version, $ClientVersion, ($folders -join ',')) -join '|'
    if ($ExpectedSignature -and $signature -cne $ExpectedSignature) { throw 'Сведения о версии или папки клиента изменились. Проверьте выбранную версию заново.' }
    return $signature
}

function Get-TankSessionPreparation([string]$GameRoot, [string]$Client, $Bundle, [string]$Update, [bool]$PrepareF8) {
    $selection = Get-TankSessionClientSelection $GameRoot $Client
    $destination = Get-TankSessionClientFolder $GameRoot $Client
    $diag = Get-TankSessionF8Diagnosis $GameRoot $Client $Bundle
    $target = if ($Update) { $Update } else { $Bundle.version }
    if (-not $Update -and @($Bundle.client_versions) -cnotcontains $Client) { throw 'Пакет не поддерживает выбранный клиент. Проверьте обновления.' }
    # A digest for a remote release becomes available only after download.
    # The updater repeats the strict digest/downgrade check under the install lock.
    Assert-TankSessionNoDowngrade ([PSCustomObject]@{version=$target}) $destination $true
    $install = [bool]($Update -or -not $diag.PackageMatches)
    $loader = $PrepareF8 -and $diag.Gameface.CanInstall
    $enable = $PrepareF8 -and $diag.CanEnable -and ($loader -or $diag.Gameface.Verified)
    $steps = @()
    if ($install) { $steps += "Установить TankSession $target в mods\$Client и сохранить копию прежних данных при замене." }
    if ($loader) { $steps += 'Установить проверенный OpenWG Gameface из локальной копии или официального выпуска.' }
    if ($enable) { $steps += 'Включить окно F8 в конфигурации этой игры.' }
    return [PSCustomObject]@{ Install = $install; Loader = $loader; Enable = $enable; Steps = $steps; Diagnosis = $diag; ClientSelection = $selection }
}

function Read-TankSessionSavedGame {
    if (-not $env:LOCALAPPDATA) { return '' }
    $state = Join-Path (Join-Path $env:LOCALAPPDATA 'TankSession Analytics') 'manager-game.txt'
    try {
        if (-not (Test-Path -LiteralPath $state -PathType Leaf)) { return '' }
        Assert-TankSessionRegularPath $state
        if ((Get-Item -LiteralPath $state).Length -gt 32768) { return '' }
        $path = [IO.File]::ReadAllText($state)
        if (-not [IO.Path]::IsPathRooted($path)) { return '' }
        return Get-TankSessionGameRoot $path
    } catch { return '' } # Moved installations can be picked again in the manager.
}

function Save-TankSessionGame([string]$GameRoot) {
    Write-TankSessionManagerState 'manager-game.txt' (Get-TankSessionGameRoot $GameRoot)
}

function Save-TankSessionPreferences($Preferences) {
    Write-TankSessionManagerState 'manager-preferences.json' ($Preferences | ConvertTo-Json -Compress)
}

function Write-TankSessionManagerState([ValidateSet('manager-game.txt','manager-preferences.json')][string]$Name, [string]$Value) {
    if (-not $env:LOCALAPPDATA) { throw 'Не найдена папка локальных настроек Windows.' }
    Assert-TankSessionRegularPath $env:LOCALAPPDATA
    $folder = Join-Path $env:LOCALAPPDATA 'TankSession Analytics'
    $null = [IO.Directory]::CreateDirectory($folder)
    Assert-TankSessionRegularPath $folder
    $state = Join-Path $folder $Name
    if (Test-Path -LiteralPath $state) {
        Assert-TankSessionRegularPath $state
        if ((Get-Item -LiteralPath $state).Length -le 32768 -and [IO.File]::ReadAllText($state) -ceq $Value) { return }
    }
    $temporary = Join-Path $folder ([Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temporary, $Value)
        if ([IO.File]::Exists($state)) { [IO.File]::Replace($temporary, $state, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $state) }
    } finally { [IO.File]::Delete($temporary) }
}

function Get-TankSessionPackageBackups([string]$GameRoot, [string]$Version) {
    $folder = Join-Path (Join-Path $GameRoot 'mods') 'tanksession_backups'
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { return @() }
    Assert-TankSessionRegularPath $folder
    return @(Get-ChildItem -LiteralPath $folder -Directory | Where-Object {
        $_.Name.StartsWith($Version + '-', [StringComparison]::Ordinal) -and
        (Test-Path -LiteralPath (Join-Path $_.FullName 'backup-manifest.json') -PathType Leaf)
    } | Sort-Object Name -Descending | Select-Object -ExpandProperty FullName)
}

function Read-TankSessionPackageBackup([string]$GameRoot, [string]$Version, [string]$Backup) {
    Assert-TankSessionRegularPath $Backup
    $backupRoot = Join-Path (Join-Path $GameRoot 'mods') 'tanksession_backups'
    Assert-TankSessionRegularPath $backupRoot
    $root = (Get-Item -LiteralPath $backupRoot).FullName.TrimEnd('\') + '\'
    $path = (Get-Item -LiteralPath $Backup).FullName
    if (-not $path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetDirectoryName($path).TrimEnd('\') -ine $root.TrimEnd('\')) { throw 'Выберите копию из папки tanksession_backups этой игры.' }
    $manifestPath = Join-Path $path 'backup-manifest.json'
    Assert-TankSessionRegularPath $manifestPath
    if ((Get-Item -LiteralPath $manifestPath).Length -gt 65536) { throw 'Слишком большой манифест копии.' }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($manifest.schema -ne 1 -or $manifest.kind -cne 'tanksession-packages' -or $manifest.client_version -cne $Version) { throw 'Копия относится к другой версии клиента.' }
    $seen = @{}
    foreach ($file in @($manifest.files)) {
        if ($file.name -cnotmatch '^ru\.tanksession\.analytics_[0-9A-Za-z._-]+\.mtmod$' -or
            $file.sha256 -cnotmatch '^[0-9a-f]{64}$' -or $seen.ContainsKey($file.name)) { throw 'Некорректный состав резервной копии.' }
        $seen[$file.name] = $true
        $member = Join-Path $path $file.name
        Assert-TankSessionRegularPath $member
        if ((Get-Item -LiteralPath $member).Length -gt 16777216 -or
            (Get-TankSessionHash $member) -cne $file.sha256) { throw 'Повреждён пакет резервной копии.' }
    }
    if ($seen.Count -lt 1 -or $seen.Count -gt 16) { throw 'Некорректное число пакетов копии.' }
    return $manifest
}

function Set-TankSessionPackages([string]$Directory, [string]$GameRoot, [string]$Version, [string]$Restore = '') {
    $bundle = Read-TankSessionBundle $Directory
    $destination = Get-TankSessionDestination $GameRoot $Version $bundle
    Assert-TankSessionGameStopped
    $source = $null
    if ($Restore) { $source = Read-TankSessionPackageBackup $GameRoot $Version $Restore }
    $mods = (Get-Item -LiteralPath $destination).Parent.FullName
    $lockPath = Join-Path $mods '.tanksession-install.lock'
    if (Test-Path -LiteralPath $lockPath) { Assert-TankSessionRegularPath $lockPath }
    $lock = $null; $saved = @(); $installed = @(); $backupPath = $null
    try {
        try { $lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
        catch { throw 'Другая операция TankSession уже работает.' }
        $current = @(Get-ChildItem -LiteralPath $destination -File | Where-Object { $_.Name -cmatch '^ru\.tanksession\.analytics_[0-9A-Za-z._-]+\.mtmod$' })
        if ($current.Count -gt 16) { throw 'Обнаружено слишком много пакетов TankSession.' }
        if ($current.Count -gt 0) {
            $backupRoot = Join-Path $mods 'tanksession_backups'
            if (Test-Path -LiteralPath $backupRoot) { Assert-TankSessionRegularPath $backupRoot }
            $backupPath = Join-Path $backupRoot ($Version + '-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path $backupPath -Force
            foreach ($file in $current) {
                Assert-TankSessionRegularPath $file.FullName
                $hash = Get-TankSessionHash $file.FullName
                $copy = Join-Path $backupPath $file.Name
                Copy-Item -LiteralPath $file.FullName -Destination $copy
                if ((Get-TankSessionHash $copy) -cne $hash) { throw 'Не удалось проверить резервную копию.' }
                $saved += [PSCustomObject]@{ name = $file.Name; sha256 = $hash }
            }
            $manifest = @{ schema = 1; kind = 'tanksession-packages'; client_version = $Version; files = @($saved) }
            [IO.File]::WriteAllText((Join-Path $backupPath 'backup-manifest.json'), ($manifest | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
        }
        Assert-TankSessionGameStopped
        foreach ($file in $saved) {
            $target = Join-Path $destination $file.name
            if ((Get-TankSessionHash $target) -cne $file.sha256) { throw 'Пакет изменился во время операции.' }
            Remove-Item -LiteralPath $target
        }
        if ($null -ne $source) {
            foreach ($file in @($source.files)) {
                $target = Join-Path $destination $file.name
                if (Test-Path -LiteralPath $target) { throw 'Место восстановления уже занято.' }
                $installed += $target
                Copy-Item -LiteralPath (Join-Path $Restore $file.name) -Destination $target
                if ((Get-TankSessionHash $target) -cne $file.sha256) { throw 'Не совпала проверка восстановленного пакета.' }
            }
        }
        return [PSCustomObject]@{ Status = $(if ($Restore) { 'restored' } else { 'uninstalled' }); Backup = $backupPath; Count = $saved.Count }
    } catch {
        $original = $_; $failed = $false
        foreach ($path in $installed) { try { [IO.File]::Delete($path) } catch { $failed = $true } }
        foreach ($file in $saved) {
            try {
                $target = Join-Path $destination $file.name
                if (-not (Test-Path -LiteralPath $target)) { Copy-Item -LiteralPath (Join-Path $backupPath $file.name) -Destination $target }
                if ((Get-TankSessionHash $target) -cne $file.sha256) { throw 'Откат не завершён.' }
            } catch { $failed = $true }
        }
        if ($failed) { throw ('Откат требует внимания. Резервные пакеты: ' + $backupPath) }
        throw $original
    } finally { if ($null -ne $lock) { $lock.Dispose() } }
}

function ConvertTo-TankSessionSemVer([string]$Value) {
    if ($Value.Length -gt 96 -or $Value -cnotmatch '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$') { throw 'Некорректная версия выпуска.' }
    $match = $Matches
    $pre = @()
    if ($match.ContainsKey(4)) { $pre = @($match[4].Split('.')) }
    # Order published rc9, rc10, ... by number. Keep Text unchanged for URLs and assets.
    if ($pre.Count -eq 1 -and $pre[0] -cmatch '^rc(0|[1-9][0-9]*)$') {
        $pre = @('rc', $Matches[1])
    }
    foreach ($part in $pre) { if ($part -match '^0[0-9]+$') { throw 'Некорректный числовой идентификатор версии.' } }
    return [PSCustomObject]@{ Major = [long]$match[1]; Minor = [long]$match[2]; Patch = [long]$match[3]; Pre = $pre; Text = $Value }
}

function Compare-TankSessionSemVer($A, $B) {
    foreach ($field in @('Major', 'Minor', 'Patch')) {
        if ($A.$field -gt $B.$field) { return 1 }
        if ($A.$field -lt $B.$field) { return -1 }
    }
    if ($A.Pre.Count -eq 0 -and $B.Pre.Count -gt 0) { return 1 }
    if ($B.Pre.Count -eq 0 -and $A.Pre.Count -gt 0) { return -1 }
    for ($i = 0; $i -lt [Math]::Min($A.Pre.Count, $B.Pre.Count); $i++) {
        $left = $A.Pre[$i]; $right = $B.Pre[$i]
        if ($left -ceq $right) { continue }
        $ln = $left -cmatch '^[0-9]+$'; $rn = $right -cmatch '^[0-9]+$'
        if ($ln -and $rn) {
            if ($left.Length -ne $right.Length) { return [Math]::Sign($left.Length - $right.Length) }
        } elseif ($ln -ne $rn) { if ($ln) { return -1 }; return 1 }
        return [Math]::Sign([string]::CompareOrdinal($left, $right))
    }
    return [Math]::Sign($A.Pre.Count - $B.Pre.Count)
}

function Select-TankSessionUpdate([object[]]$Releases, [string]$Current, [bool]$IncludePrerelease = $false) {
    $installed = ConvertTo-TankSessionSemVer $Current
    $newest = $installed; $candidate = $null
    foreach ($release in $Releases) {
        try {
            if ($release.draft -ne $false -or ($release.prerelease -ne $false -and -not $IncludePrerelease) -or
                $release.tag_name -cnotmatch '^v[0-9]') { continue }
            $version = ConvertTo-TankSessionSemVer $release.tag_name.Substring(1)
            if (($version.Pre.Count -gt 0) -ne [bool]$release.prerelease) { continue }
            if ((Compare-TankSessionSemVer $version $newest) -le 0) { continue }
            $asset = @($release.assets | Where-Object { $_.name -ceq ('TankSession_Analytics_' + $version.Text + '_Windows.zip') -and $_.state -ceq 'uploaded' })
            if ($asset.Count -ne 1) { continue }
            $newest = $version; $candidate = $version.Text
        } catch { continue }
    }
    return [PSCustomObject]@{ Current = $Current; Available = $candidate; Url = $(if ($candidate) { 'https://github.com/xeemoff/tanksession-analytics/releases/tag/v' + $candidate } else { 'https://github.com/xeemoff/tanksession-analytics/releases' }) }
}

function Get-TankSessionUpdate([string]$Current, [bool]$IncludePrerelease = $false, [scriptblock]$Progress = $null) {
    $response = @(Get-TankSessionReleaseJson '?per_page=100' $Progress)
    return Select-TankSessionUpdate $response $Current $IncludePrerelease
}

. (Join-Path $PSScriptRoot 'Update-TankSession.ps1')
