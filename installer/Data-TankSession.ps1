#requires -Version 5.1
# Offline, snapshot-based history transfer. Dot-source Install-TankSession.ps1 first.
Add-Type -AssemblyName System.IO.Compression

function Get-TankSessionEntryHash($Entry) {
    # ZIP directory lengths are untrusted: count actual inflated bytes too.
    $input = $Entry.Open(); $hasher = [Security.Cryptography.SHA256]::Create()
    try {
        $buffer = New-Object byte[] 81920
        [long]$total = 0
        while (($count = $input.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $total += $count
            if ($total -gt $Entry.Length) { throw 'Распакованный размер отличается от заголовка ZIP.' }
            $null = $hasher.TransformBlock($buffer, 0, $count, $buffer, 0)
        }
        if ($total -ne $Entry.Length) { throw 'Неполный файл внутри архива истории.' }
        $null = $hasher.TransformFinalBlock((New-Object byte[] 0), 0, 0)
        return [BitConverter]::ToString($hasher.Hash).Replace('-', '').ToLowerInvariant()
    } finally { $hasher.Dispose(); $input.Dispose() }
}

function Test-TankSessionDataName([string]$Name, [bool]$Local = $false) {
    return ($Local -and $Name -ceq 'battles.jsonl.pending.jsonl') -or ($Name -cin @('battles.jsonl', 'settings.json', 'goals.json')) -or
        ($Name -cmatch '^profiles/[0-9a-f]{64}\.json(?:\.bak)?(?:\.rollback)?\z')
}

function Get-TankSessionDataRoot([string]$GameRoot) {
    if (-not (Test-Path -LiteralPath $GameRoot -PathType Container)) { throw 'Папка игры не найдена.' }
    Assert-TankSessionRegularPath $GameRoot
    $mods = Join-Path (Get-Item -LiteralPath $GameRoot).FullName 'mods'
    if (-not (Test-Path -LiteralPath $mods -PathType Container)) { throw 'Папка mods не найдена.' }
    Assert-TankSessionRegularPath $mods
    $configs = Join-Path $mods 'configs'
    if (Test-Path -LiteralPath $configs) { Assert-TankSessionRegularPath $configs }
    $root = Join-Path $configs 'tanksession_analytics'
    if (Test-Path -LiteralPath $root) { Assert-TankSessionRegularPath $root }
    return $root
}

function Get-TankSessionDataFiles([string]$Root, [bool]$Local = $false) {
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return @() }
    Assert-TankSessionRegularPath $Root
    $files = @()
    $names = @('battles.jsonl', 'settings.json', 'goals.json')
    if ($Local) { $names += 'battles.jsonl.pending.jsonl' }
    foreach ($name in $names) {
        $path = Join-Path $Root $name
        if (Test-Path -LiteralPath $path) {
            Assert-TankSessionRegularPath $path
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Вместо файла истории обнаружен каталог.' }
            $files += [PSCustomObject]@{ Name = $name; Path = $path }
        }
    }
    $profiles = Join-Path $Root 'profiles'
    if (Test-Path -LiteralPath $profiles) {
        Assert-TankSessionRegularPath $profiles
        foreach ($file in @(Get-ChildItem -LiteralPath $profiles -File | Sort-Object Name)) {
            $relative = 'profiles/' + $file.Name
            if (Test-TankSessionDataName $relative) {
                Assert-TankSessionRegularPath $file.FullName
                $files += [PSCustomObject]@{ Name = $relative; Path = $file.FullName }
            }
        }
    }
    if ($files.Count -gt 512) { throw 'Слишком много профилей для архива.' }
    return $files
}

function New-TankSessionBackupPath([string]$GameRoot, [string]$Kind) {
    if ($Kind -notin @('data', 'packages')) { throw 'Неизвестный вид резервной копии.' }
    $folder = Join-Path (Join-Path $GameRoot 'mods') ('tanksession_' + $Kind + '_backups')
    if (Test-Path -LiteralPath $folder) { Assert-TankSessionRegularPath $folder }
    else { $null = New-Item -ItemType Directory -Path $folder }
    return Join-Path $folder ([DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N'))
}

function Export-TankSessionHistory([string]$GameRoot, [string]$ArchivePath) {
    # Public export shares the manager lock. Install/import call the internal
    # writer only while already owning that lock, so snapshots cannot mix two
    # manager transactions across journal/profile files.
    Assert-TankSessionGameStopped
    $null = Get-TankSessionDataRoot $GameRoot
    $lockPath = Join-Path (Join-Path $GameRoot 'mods') '.tanksession-install.lock'
    if (Test-Path -LiteralPath $lockPath) { Assert-TankSessionRegularPath $lockPath }
    $lock = $null
    try {
        try { $lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
        catch { throw 'Другая операция TankSession уже работает.' }
        return Write-TankSessionHistorySnapshot $GameRoot $ArchivePath
    } finally { if ($null -ne $lock) { $lock.Dispose() } }
}

function Write-TankSessionHistorySnapshot([string]$GameRoot, [string]$ArchivePath, [string]$InstallationId = '') {
    # Internal operation: the caller owns .tanksession-install.lock.
    Assert-TankSessionGameStopped
    $root = Get-TankSessionDataRoot $GameRoot
    $files = @(Get-TankSessionDataFiles $root ($InstallationId -ne ''))
    if ($files.Count -eq 0) { throw 'Нет истории или настроек для сохранения.' }
    $archiveFull = [IO.Path]::GetFullPath($ArchivePath)
    $parent = [IO.Path]::GetDirectoryName($archiveFull)
    Assert-TankSessionRegularPath $parent
    if (Test-Path -LiteralPath $archiveFull) { throw 'Архив уже существует. Выберите новое имя.' }
    # Sharing.Read prevents modification of an input while its bytes are copied.
    $temporary = Join-Path $parent ('.tanksession-export-' + [Guid]::NewGuid().ToString('N'))
    $archive = $null
    try {
        $archive = [IO.Compression.ZipFile]::Open($temporary, [IO.Compression.ZipArchiveMode]::Create)
        $members = @()
        [long]$total = 0
        foreach ($file in $files) {
            $input = [IO.File]::Open($file.Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
            try {
                $total += $input.Length
                if ($input.Length -gt 134217728 -or $total -gt 268435456) { throw 'История превышает предел архива: 128 МиБ на файл, 256 МиБ всего.' }
                $hasher = [Security.Cryptography.SHA256]::Create()
                try { $digest = [BitConverter]::ToString($hasher.ComputeHash($input)).Replace('-', '').ToLowerInvariant() }
                finally { $hasher.Dispose() }
                $input.Position = 0
                $entry = $archive.CreateEntry($file.Name, [IO.Compression.CompressionLevel]::Optimal)
                $out = $entry.Open()
                try { $input.CopyTo($out) } finally { $out.Dispose() }
                $members += [PSCustomObject]@{ path = $file.Name; size = $input.Length; sha256 = $digest }
            } finally { $input.Dispose() }
        }
        $manifest = @{ schema = 1; kind = 'tanksession-history'; created_at = [DateTime]::UtcNow.ToString('o'); files = @($members) }
        if ($InstallationId) {
            $manifest.schema = 2
            $manifest.kind = 'tanksession-local-history'
            $manifest.installation_id = $InstallationId
        }
        $entry = $archive.CreateEntry('history-manifest.json', [IO.Compression.CompressionLevel]::Optimal)
        $out = $entry.Open()
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes(($manifest | ConvertTo-Json -Depth 6 -Compress))
            $out.Write($bytes, 0, $bytes.Length)
        } finally { $out.Dispose() }
        $archive.Dispose(); $archive = $null
        # Reopen and verify every copied byte before publishing the archive.
        $null = Read-TankSessionHistoryArchive $temporary '' $InstallationId
        Assert-TankSessionGameStopped
        [IO.File]::Move($temporary, $archiveFull)
        return [PSCustomObject]@{ Status = 'exported'; Path = $archiveFull; Files = $members.Count; Sha256 = (Get-TankSessionHash $archiveFull) }
    } finally {
        if ($null -ne $archive) { $archive.Dispose() }
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
}

function Read-TankSessionHistoryArchive([string]$ArchivePath, [string]$Staging = '', [string]$InstallationId = '') {
    Assert-TankSessionRegularPath $ArchivePath
    if ((Get-Item -Force -LiteralPath $ArchivePath).Length -gt 285212672) { throw 'Архив истории слишком велик.' }
    $archive = [IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        if ($archive.Entries.Count -lt 2 -or $archive.Entries.Count -gt 513) { throw 'Неверный состав архива истории.' }
        $manifestEntry = $archive.GetEntry('history-manifest.json')
        if ($null -eq $manifestEntry -or $manifestEntry.Length -gt 131072) { throw 'Нет допустимого манифеста истории.' }
        $input = $manifestEntry.Open(); $memory = New-Object IO.MemoryStream
        try {
            $buffer = New-Object byte[] 8192
            while (($count = $input.Read($buffer, 0, $buffer.Length)) -gt 0) {
                if ($memory.Length + $count -gt 131072) { throw 'Манифест превышает лимит размера.' }
                $memory.Write($buffer, 0, $count)
            }
            $utf8 = New-Object Text.UTF8Encoding $false, $true
            $manifest = $utf8.GetString($memory.ToArray()) | ConvertFrom-Json
        } finally { $input.Dispose(); $memory.Dispose() }
        $localSnapshot = $manifest.schema -eq 2 -and $manifest.kind -ceq 'tanksession-local-history'
        if ($localSnapshot) {
            $stamp = $manifest.created_at
            if ($stamp -isnot [DateTime] -and ($stamp -isnot [string] -or $stamp -cnotmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{7}Z\z')) {
                throw 'Некорректное время создания локальной копии.'
            }
            $created = ([DateTimeOffset]$stamp).UtcDateTime
            if ($created -gt [DateTime]::UtcNow.AddMinutes(5)) { throw 'Время создания локальной копии в будущем.' }
            if ($InstallationId -cnotmatch '^[a-f0-9]{32}\z' -or $manifest.installation_id -cne $InstallationId) {
                throw 'Локальная копия относится к другой установке игры. Для переноса используйте экспорт истории.'
            }
        } elseif ($manifest.schema -ne 1 -or $manifest.kind -cne 'tanksession-history') { throw 'Неизвестный формат истории.' }
        $expected = @{}
        [long]$expanded = 0
        foreach ($member in @($manifest.files)) {
            if (-not (Test-TankSessionDataName $member.path $localSnapshot) -or $expected.ContainsKey($member.path) -or
                $member.sha256 -cnotmatch '^[0-9a-f]{64}$' -or
                $member.size -isnot [ValueType] -or $member.size -is [bool] -or
                $member.size -lt 0 -or $member.size -gt 134217728 -or
                [long]$member.size -ne $member.size) { throw 'Некорректный файл в манифесте истории.' }
            $expanded += $member.size
            if ($expanded -gt 268435456) { throw 'Слишком большой распакованный архив.' }
            $expected[$member.path] = $member
        }
        if ($expected.Count -lt 1 -or $expected.Count -gt 512 -or $expected.Count + 1 -ne $archive.Entries.Count) {
            throw 'Состав архива отличается от манифеста истории.'
        }
        $seen = @{}
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName
            if ($seen.ContainsKey($name)) { throw 'Повторяющееся имя в архиве истории.' }
            $seen[$name] = $true
            if ($name -ceq 'history-manifest.json') { continue }
            if (-not (Test-TankSessionDataName $name $localSnapshot) -or -not $expected.ContainsKey($name) -or
                $entry.Length -ne $expected[$name].size) { throw 'Небезопасный путь или размер в архиве истории.' }
            $digest = Get-TankSessionEntryHash $entry
            if ($digest -cne $expected[$name].sha256) { throw 'SHA-256 файла истории не совпадает.' }
            if (-not [string]::IsNullOrEmpty($Staging)) {
                $destination = Join-Path $Staging ($name.Replace('/', [IO.Path]::DirectorySeparatorChar))
                $folder = [IO.Path]::GetDirectoryName($destination)
                if (-not (Test-Path -LiteralPath $folder)) { $null = New-Item -ItemType Directory -Path $folder }
                $input = $entry.Open()
                $output = [IO.File]::Open($destination, [IO.FileMode]::CreateNew)
                try { $input.CopyTo($output); $output.Flush($true) } finally { $output.Dispose(); $input.Dispose() }
                if ((Get-TankSessionHash $destination) -cne $expected[$name].sha256) { throw 'Изменились данные при распаковке истории.' }
            }
        }
        return $manifest
    } finally { $archive.Dispose() }
}

function Import-TankSessionHistory([string]$GameRoot, [string]$ArchivePath) {
    Assert-TankSessionGameStopped
    $root = Get-TankSessionDataRoot $GameRoot
    $mods = Join-Path $GameRoot 'mods'
    $lockPath = Join-Path $mods '.tanksession-install.lock'
    if (Test-Path -LiteralPath $lockPath) { Assert-TankSessionRegularPath $lockPath }
    $lock = $null; $stage = $null; $backup = $null; $applied = @()
    try {
        try { $lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
        catch { throw 'Другая операция TankSession уже работает.' }
        $stage = Join-Path $mods ('.tanksession-import-' + [Guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $stage
        $installationId = Get-TankSessionSnapshotId $GameRoot
        $manifest = Read-TankSessionHistoryArchive $ArchivePath $stage $installationId
        $localSnapshot = $manifest.kind -ceq 'tanksession-local-history'
        if (-not $localSnapshot) { $installationId = '' }
        # A rollback-only snapshot must not silently lose to an unrelated
        # current destination: Workspace deliberately prefers a valid main
        # file. Refuse this merge before creating a backup or editing data.
        $incoming = @{}
        foreach ($member in @($manifest.files)) { $incoming[$member.path] = $true }
        foreach ($member in @($manifest.files)) {
            if ($member.path -cnotmatch '^profiles/[0-9a-f]{64}\.json(?:\.bak)?\.rollback\z') { continue }
            $mainName = $member.path.Substring(0, $member.path.Length - '.rollback'.Length)
            if ($incoming.ContainsKey($mainName)) { continue }
            $mainPath = Join-Path $root ($mainName.Replace('/', [IO.Path]::DirectorySeparatorChar))
            $mainParent = [IO.Path]::GetDirectoryName($mainPath)
            if (Test-Path -LiteralPath $mainParent) { Assert-TankSessionRegularPath $mainParent }
            if (Test-Path -LiteralPath $mainPath) {
                throw 'Архив содержит только файл восстановления .rollback, а соответствующий основной файл уже существует. Восстановите архив в отдельную копию данных без этого основного файла. Исходные данные не изменены.'
            }
        }
        $existing = @(Get-TankSessionDataFiles $root $localSnapshot)
        if ($existing.Count -gt 0) {
            $backup = (New-TankSessionBackupPath $GameRoot 'data') + '.zip'
            $null = Write-TankSessionHistorySnapshot $GameRoot $backup $installationId
        }
        $before = @{}
        if ($backup) {
            foreach ($file in @((Read-TankSessionHistoryArchive $backup '' $installationId).files)) { $before[$file.path] = $file.sha256 }
        }
        # A verified old snapshot exists before any destination can be replaced.
        $rollback = Join-Path $stage '_rollback'
        $null = New-Item -ItemType Directory -Path $rollback
        if (-not (Test-Path -LiteralPath $root)) { $null = New-Item -ItemType Directory -Path $root -Force }
        Assert-TankSessionRegularPath $root
        foreach ($member in @($manifest.files)) {
            Assert-TankSessionGameStopped
            $relative = $member.path.Replace('/', [IO.Path]::DirectorySeparatorChar)
            $destination = Join-Path $root $relative
            $parent = [IO.Path]::GetDirectoryName($destination)
            if (Test-Path -LiteralPath $parent) { Assert-TankSessionRegularPath $parent }
            else { $null = New-Item -ItemType Directory -Path $parent }
            $previous = $null
            if (Test-Path -LiteralPath $destination) {
                Assert-TankSessionRegularPath $destination
                if (-not (Test-Path -LiteralPath $destination -PathType Leaf)) { throw 'Файл истории перекрыт каталогом.' }
                if (-not $before.ContainsKey($member.path) -or (Get-TankSessionHash $destination) -cne $before[$member.path]) {
                    throw 'История изменилась после резервирования. Закройте игру и просмотр истории.'
                }
                $previous = Join-Path $rollback ([Guid]::NewGuid().ToString('N'))
                [IO.File]::Replace((Join-Path $stage $relative), $destination, $previous)
            } else {
                if ($before.ContainsKey($member.path)) { throw 'Файл истории удалён во время импорта.' }
                [IO.File]::Move((Join-Path $stage $relative), $destination)
            }
            $applied += [PSCustomObject]@{ Destination = $destination; Previous = $previous }
            # Replace saved the bytes actually displaced atomically. Verify
            # those, not only the earlier pre-check; roll back a late writer.
            if ($previous -and (Get-TankSessionHash $previous) -cne $before[$member.path]) {
                throw 'История изменилась непосредственно при замене; восстановлены последние исходные данные.'
            }
            if ((Get-TankSessionHash $destination) -cne $member.sha256) { throw 'Не совпала проверка установленной истории.' }
        }
        # In a same-install snapshot, a missing pending journal represents an empty queue.
        # Keep displaced bytes in the rollback area until the transaction completes.
        $pending = 'battles.jsonl.pending.jsonl'
        if ($localSnapshot -and -not $incoming.ContainsKey($pending) -and $before.ContainsKey($pending)) {
            Assert-TankSessionGameStopped
            $destination = Join-Path $root $pending
            Assert-TankSessionRegularPath $destination
            $previous = Join-Path $rollback ([Guid]::NewGuid().ToString('N'))
            [IO.File]::Move($destination, $previous)
            $applied += [PSCustomObject]@{ Destination = $destination; Previous = $previous }
            if ((Get-TankSessionHash $previous) -cne $before[$pending]) { throw 'Очередь изменилась при восстановлении.' }
        }
        return [PSCustomObject]@{ Status = 'imported'; Files = @($manifest.files).Count; Backup = $backup }
    } catch {
        $original = $_; $failed = $false
        for ($i = $applied.Count - 1; $i -ge 0; $i--) {
            try {
                $item = $applied[$i]
                if ($null -ne $item.Previous) {
                    # Windows PowerShell can coerce a null string argument to
                    # an empty backup path. Use a real staging path instead.
                    $discard = Join-Path $rollback ([Guid]::NewGuid().ToString('N'))
                    if ([IO.File]::Exists($item.Destination)) {
                        [IO.File]::Replace($item.Previous, $item.Destination, $discard)
                        [IO.File]::Delete($discard)
                    } else {
                        [IO.File]::Move($item.Previous, $item.Destination)
                    }
                }
                else { [IO.File]::Delete($item.Destination) }
            } catch { $failed = $true }
        }
        if ($failed) {
            $savedStage = $stage; $stage = $null
            throw ('Импорт не завершён; сохранена копия ' + $backup + '. Файлы для ручного восстановления: ' + $savedStage)
        }
        throw $original
    } finally {
        try {
            if ($null -ne $stage -and (Test-Path -LiteralPath $stage)) { Remove-Item -LiteralPath $stage -Recurse -Force }
        } finally { if ($null -ne $lock) { $lock.Dispose() } }
    }
}

function Get-TankSessionPeriodicFolder([string]$GameRoot) {
    $null = Get-TankSessionDataRoot $GameRoot
    $backups = Join-Path (Join-Path $GameRoot 'mods') 'tanksession_data_backups'
    $periodic = Join-Path $backups 'periodic'
    foreach ($folder in @($backups, $periodic)) {
        if (Test-Path -LiteralPath $folder) { Assert-TankSessionRegularPath $folder }
    }
    return $periodic
}

function Get-TankSessionSnapshotId([string]$GameRoot, [switch]$Create) {
    $folder = Get-TankSessionPeriodicFolder $GameRoot
    $marker = Join-Path $folder 'installation.id'
    # Creation only happens while holding the game-wide manager lock.
    if (-not (Test-Path -LiteralPath $marker)) {
        if (-not $Create) { return '' }
        $null = [IO.Directory]::CreateDirectory($folder)
        Assert-TankSessionRegularPath $folder
        $tmp = Join-Path $folder ([Guid]::NewGuid().ToString('N') + '.tmp')
        try {
            [IO.File]::WriteAllText($tmp, [Guid]::NewGuid().ToString('N'))
            [IO.File]::Move($tmp, $marker)
        } finally { [IO.File]::Delete($tmp) }
    }
    Assert-TankSessionRegularPath $marker
    if ((Get-Item -LiteralPath $marker).Length -ne 32) { return '' }
    $id = [IO.File]::ReadAllText($marker)
    if ($id -cmatch '^[a-f0-9]{32}\z') { return $id }
    return ''
}

function Get-TankSessionPeriodicFiles([string]$Folder) {
    if (Test-Path -LiteralPath $Folder -PathType Container) {
        Get-ChildItem -LiteralPath $Folder -File -Filter 'periodic-*.zip' | Where-Object {
            $_.Name -cmatch '^periodic-[0-9]{8}-[0-9]{6}-[0-9a-f]{32}\.zip\z' -and
                ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0
        } | Sort-Object Name -Descending
    }
}

function Enter-TankSessionMaintenance([string]$GameRoot) {
    $null = Get-TankSessionDataRoot $GameRoot
    Assert-TankSessionGameStopped
    $lockPath = Join-Path (Join-Path $GameRoot 'mods') '.tanksession-install.lock'
    if (Test-Path -LiteralPath $lockPath) { Assert-TankSessionRegularPath $lockPath }
    return [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
}

function Invoke-TankSessionScheduledBackup([string]$GameRoot, [ValidateRange(0,365)][int]$BackupDays) {
    $status = [PSCustomObject]@{ Message = ''; Path = $null }
    if ($BackupDays -eq 0) { $status.Message = 'Копирование по интервалу выключено.'; return $status }
    $files = @(Get-TankSessionDataFiles (Get-TankSessionDataRoot $GameRoot) $true)
    if (-not $files.Count) { $status.Message = 'Для первой копии нужны история или настройки.'; return $status }
    try { $lock = Enter-TankSessionMaintenance $GameRoot }
    catch { $status.Message = 'Копирование отложено. ' + $_.Exception.Message; return $status }
    try {
        $folder = Get-TankSessionPeriodicFolder $GameRoot
        $id = Get-TankSessionSnapshotId $GameRoot -Create
        if (-not $id) { throw 'Повреждён идентификатор локальных копий.' }
        $cutoff = [DateTime]::UtcNow.AddDays(-$BackupDays)
        foreach ($file in @(Get-TankSessionPeriodicFiles $folder)) {
            if ($file.LastWriteTimeUtc -lt $cutoff) { continue }
            try { $manifest = Read-TankSessionHistoryArchive $file.FullName '' $id } catch { continue }
            if ($manifest.kind -ceq 'tanksession-local-history') {
                $created = ([DateTimeOffset]$manifest.created_at).UtcDateTime
                if ($created -ge $cutoff -and $created -le [DateTime]::UtcNow) {
                    $status.Path = $file.FullName; $status.Message = 'Есть свежая проверенная копия.'; return $status
                }
            }
        }
        $name = 'periodic-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N') + '.zip'
        $result = Write-TankSessionHistorySnapshot $GameRoot (Join-Path $folder $name) $id
        $status.Path = $result.Path; $status.Message = 'Сохранена локальная копия: ' + $result.Path
        return $status
    } finally { $lock.Dispose() }
}

function Get-TankSessionPruneCandidates([string]$GameRoot, [ValidateRange(1,100)][int]$Retain) {
    $folder = Get-TankSessionPeriodicFolder $GameRoot
    $id = Get-TankSessionSnapshotId $GameRoot
    if (-not $id) { return }
    $kept = 0
    foreach ($file in @(Get-TankSessionPeriodicFiles $folder)) {
        try { $manifest = Read-TankSessionHistoryArchive $file.FullName '' $id } catch { continue }
        if ($manifest.kind -cne 'tanksession-local-history') { continue }
        if ($kept -ge $Retain) { $file.FullName }
        $kept++
    }
}

function Remove-TankSessionPruneCandidates([string]$GameRoot, [ValidateRange(1,100)][int]$Retain, [string[]]$SelectedPaths) {
    $lock = Enter-TankSessionMaintenance $GameRoot
    try {
        $eligible = @(Get-TankSessionPruneCandidates $GameRoot $Retain)
        foreach ($path in $SelectedPaths) {
            if ($eligible -cnotcontains $path) { throw 'Список копий изменился. Откройте предварительный просмотр заново.' }
        }
        foreach ($path in $SelectedPaths) {
            Assert-TankSessionRegularPath $path
            [IO.File]::Delete($path)
        }
    } finally { $lock.Dispose() }
}

function New-TankSessionGuiLauncher([string]$Target) {
    # A desktop shortcut is optional. Build the GUI entry point only on request,
    # outside the signed-off file list used for manager upgrades. Both the icon
    # and this fixed source travel inside the existing Windows bundle.
    $source = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;

internal static class TankSessionLauncher {
    [STAThread]
    private static int Main() {
        try {
            string root = AppDomain.CurrentDomain.BaseDirectory;
            string script = Path.Combine(root, "Start-TankSession.ps1");
            if (!File.Exists(script))
                throw new FileNotFoundException("Не найден Start-TankSession.ps1. Проверьте папку менеджера.");
            var start = new ProcessStartInfo {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = "-NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File \"" + script + "\"",
                WorkingDirectory = root,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardError = true
            };
            using (Process manager = Process.Start(start)) {
                string error = manager.StandardError.ReadToEnd().Trim();
                manager.WaitForExit();
                if (manager.ExitCode == 0) return 0;
                throw new Exception(error.Length == 0 ? "Код завершения " + manager.ExitCode : error);
            }
        } catch (Exception error) {
            MessageBox.Show("Не удалось запустить менеджер. " + error.Message,
                "TankSession Analytics", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
'@
    $icon = [IO.Path]::ChangeExtension($Target, '.ico')
    $compiler = New-Object Microsoft.CSharp.CSharpCodeProvider
    try {
        [IO.File]::WriteAllBytes($icon, (Get-TankSessionIconBytes))
        $options = New-Object System.CodeDom.Compiler.CompilerParameters
        $options.GenerateExecutable = $true
        $options.OutputAssembly = $Target
        $options.CompilerOptions = '/target:winexe /win32icon:"' + $icon + '"'
        $null = $options.ReferencedAssemblies.Add('System.Windows.Forms.dll')
        $null = $options.ReferencedAssemblies.Add('System.dll')
        $result = $compiler.CompileAssemblyFromSource($options, [string[]]@($source))
        if ($result.Errors.HasErrors) { throw ('Не удалось собрать приложение для ярлыка. ' + $result.Errors[0].ErrorText) }
    } finally { $compiler.Dispose(); [IO.File]::Delete($icon) }
}

function Initialize-TankSessionShellLink {
    # WScript.Shell can reject paths outside the current Windows ANSI code page.
    # Use the Unicode shell interface for both reading old links and writing new ones.
    if ('TankSession.ShellLink' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;

namespace TankSession {
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    internal class Shortcut {}

    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellLinkW {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int capacity, IntPtr data, uint flags);
        void GetIDList(out IntPtr list);
        void SetIDList(IntPtr list);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int capacity);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int capacity);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string path);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int capacity);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetHotkey(out short hotkey);
        void SetHotkey(short hotkey);
        void GetShowCmd(out int cmd);
        void SetShowCmd(int cmd);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int capacity, out int index);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string path, int index);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint reserved);
        void Resolve(IntPtr window, uint flags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
    }

    public static class ShellLink {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        public static extern void SHChangeNotify(int eventId, uint flags, string item, IntPtr reserved);

        public static bool IsManagerLink(string file, string legacy, string launcher) {
            var link = (IShellLinkW)new Shortcut();
            try {
                ((System.Runtime.InteropServices.ComTypes.IPersistFile)link).Load(file, 0);
                var path = new StringBuilder(32768);
                var args = new StringBuilder(32768);
                link.GetPath(path, path.Capacity, IntPtr.Zero, 4); // SLGP_RAWPATH, no resolving
                link.GetArguments(args, args.Capacity);
                return args.Length == 0 && (String.Equals(path.ToString(), legacy, StringComparison.OrdinalIgnoreCase)
                    || String.Equals(path.ToString(), launcher, StringComparison.OrdinalIgnoreCase));
            } finally { Marshal.FinalReleaseComObject(link); }
        }

        public static void Create(string file, string target, string directory) {
            var link = (IShellLinkW)new Shortcut();
            try {
                link.SetPath(target);
                link.SetWorkingDirectory(directory);
                link.SetIconLocation(target, 0);
                link.SetDescription("Менеджер TankSession Analytics");
                ((System.Runtime.InteropServices.ComTypes.IPersistFile)link).Save(file, true);
            } finally { Marshal.FinalReleaseComObject(link); }
        }
    }
}
'@
}

function Send-TankSessionShellChange([int]$EventId, [string]$ItemPath) {
    $SHCNF_PATHW = 0x0005
    $SHCNF_FLUSHNOWAIT = 0x2000
    [TankSession.ShellLink]::SHChangeNotify($EventId, ($SHCNF_PATHW -bor $SHCNF_FLUSHNOWAIT), $ItemPath, [IntPtr]::Zero)
}

function New-TankSessionDesktopShortcut {
    [CmdletBinding()]
    param(
        [string]$ManagerRoot,
        [string]$Desktop = [Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory)
    )
    $legacy = (Get-Item -LiteralPath (Join-Path $ManagerRoot 'manager.cmd')).FullName
    Assert-TankSessionRegularPath $legacy
    $root = [IO.Path]::GetDirectoryName($legacy)
    Assert-TankSessionRegularPath (Join-Path $root 'Start-TankSession.ps1')
    if (-not $Desktop -or -not [IO.Directory]::Exists($Desktop)) { throw 'Windows не вернула путь к рабочему столу.' }
    $Desktop = [IO.Path]::GetFullPath($Desktop)
    $path = Join-Path $Desktop 'TankSession Analytics.lnk'
    $target = Join-Path $root 'TankSession Analytics.exe'
    $receipt = Join-Path $root '.tanksession-launcher.sha256'
    Initialize-TankSessionShellLink
    $previous = ''
    if (Test-Path -LiteralPath $path) {
        Assert-TankSessionRegularPath $path
        $previous = Get-TankSessionHash $path
        if (-not [TankSession.ShellLink]::IsManagerLink($path, $legacy, $target)) {
            throw 'Ярлык с таким именем уже существует и указывает в другое место.'
        }
    }
    $id = [Guid]::NewGuid().ToString('N')
    $tmpLink = Join-Path $Desktop ($id + '.lnk')
    $tmpExe = Join-Path $root ($id + '.exe')
    $tmpReceipt = Join-Path $root ($id + '.tmp')
    $createdExe = $false; $createdReceipt = $false
    try {
        if ((Test-Path -LiteralPath $target) -or (Test-Path -LiteralPath $receipt)) {
            foreach ($file in @($target, $receipt)) {
                if (-not [IO.File]::Exists($file)) { throw 'Конфликт файлов запуска. Проверьте папку менеджера.' }
                Assert-TankSessionRegularPath $file
            }
            if ((Get-Item -LiteralPath $receipt -Force).Length -ne 64 -or
                [IO.File]::ReadAllText($receipt) -cne (Get-TankSessionHash $target)) {
                throw 'Существующий файл запуска не прошёл проверку. Файлы оставлены без изменений.'
            }
        } else {
            New-TankSessionGuiLauncher $tmpExe
            [IO.File]::WriteAllText($tmpReceipt, (Get-TankSessionHash $tmpExe))
            [IO.File]::Move($tmpExe, $target)
            $createdExe = $true
            [IO.File]::Move($tmpReceipt, $receipt)
            $createdReceipt = $true
        }
        [TankSession.ShellLink]::Create($tmpLink, $target, $root)
        if ($previous) {
            Assert-TankSessionRegularPath $path
            if ((Get-TankSessionHash $path) -cne $previous) { throw 'Ярлык изменился. Повторите создание.' }
            [IO.File]::Replace($tmpLink, $path, [NullString]::Value)
        } else { [IO.File]::Move($tmpLink, $path) }
    } catch {
        if ($createdReceipt) { [IO.File]::Delete($receipt) }
        if ($createdExe) { [IO.File]::Delete($target) }
        throw
    } finally {
        foreach ($file in @($tmpLink, $tmpExe, $tmpReceipt)) { [IO.File]::Delete($file) }
    }
    # Only announce the committed link. A shell failure must never roll back its launcher.
    try {
        $SHCNE_CREATE = 0x0002
        $SHCNE_UPDATEITEM = 0x2000
        $SHCNE_UPDATEDIR = 0x1000
        $eventId = if ($previous) { $SHCNE_UPDATEITEM } else { $SHCNE_CREATE }
        Send-TankSessionShellChange $eventId $path
        # The desktop may have missed the original creation, even on a repeated click.
        Send-TankSessionShellChange $SHCNE_UPDATEDIR $Desktop
    } catch {
        Write-Warning 'Ярлык сохранён. Не удалось уведомить Проводник. Если значок не виден, нажмите F5 на рабочем столе.'
    }
    return $path
}
