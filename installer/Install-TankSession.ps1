#requires -Version 5.1
<#
TankSession Analytics installer. Run from the extracted Windows ZIP. Package
installation and the manager's optional OpenWG / F8 repairs are separate actions.
#>
[CmdletBinding()]
param(
    [string]$GamePath,
    [string]$ClientVersion,
    [switch]$CheckOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -AssemblyName System.Runtime.Serialization

function Get-TankSessionHash([string]$Path) {
    # Windows PowerShell launched through another runtime can inherit a
    # PowerShell Core PSModulePath where the Get-FileHash function is unavailable.
    # Hash the file directly with the .NET runtime already required by this script.
    $stream = [IO.File]::OpenRead($Path)
    try {
        $hasher = [Security.Cryptography.SHA256]::Create()
        try { return [BitConverter]::ToString($hasher.ComputeHash($stream)).Replace('-', '').ToLowerInvariant() }
        finally { $hasher.Dispose() }
    } finally { $stream.Dispose() }
}

function Assert-TankSessionRegularPath([string]$Path) {
    # Reject directory junctions as well as symlinks before deriving paths.
    $current = Get-Item -LiteralPath $Path -Force
    while ($null -ne $current) {
        if (($current.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Путь содержит ссылку или junction: $($current.FullName)"
        }
        if ($current -is [IO.DirectoryInfo]) { $current = $current.Parent }
        else { $current = $current.Directory }
    }
}

function Assert-TankSessionGameStopped {
    # Conservative: a running second installation is also a reason to stop.
    $running = @(Get-Process -Name 'WorldOfTanks', 'Tanki' -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        throw 'Закройте клиент «Мира танков» перед установкой. Установщик не завершает процессы.'
    }
}

function Read-TankSessionBundle([string]$Directory) {
    Assert-TankSessionRegularPath $Directory
    $manifestPath = Join-Path $Directory 'manifest.json'
    Assert-TankSessionRegularPath $manifestPath
    if ((Get-Item -LiteralPath $manifestPath).Length -gt 65536) { throw 'Слишком большой manifest.json.' }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($manifest.schema -ne 1 -or $manifest.id -cne 'ru.tanksession.analytics') {
        throw 'Неподдерживаемый manifest.json.'
    }
    if ($manifest.version -notmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?$' -or
        $manifest.package -cne ('ru.tanksession.analytics_' + $manifest.version + '.mtmod') -or
        $manifest.sha256 -notmatch '^[0-9a-fA-F]{64}$') {
        throw 'Некорректные имя, версия или контрольная сумма пакета.'
    }
    if ($manifest.channel -notin @('stable', 'prerelease') -or
        $manifest.native_validation -notin @('pending', 'verified') -or
        ($manifest.channel -eq 'stable' -and $manifest.native_validation -ne 'verified')) {
        throw 'Некорректный статус выпуска.'
    }
    $versions = @($manifest.client_versions)
    if ($versions.Count -eq 0 -or $versions.Count -gt 8) { throw 'Не указана версия клиента.' }
    foreach ($version in $versions) {
        if ($version -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw 'Некорректная версия клиента.' }
    }
    $packagePath = Join-Path $Directory $manifest.package
    Assert-TankSessionRegularPath $packagePath
    $package = Get-Item -LiteralPath $packagePath
    if ($package.PSIsContainer -or $package.Length -gt 16777216 -or
        $package.Length -ne $manifest.package_size) { throw 'Некорректный размер .mtmod.' }
    if ((Get-TankSessionHash $packagePath) -cne $manifest.sha256.ToLowerInvariant()) {
        throw 'SHA-256 пакета не совпадает. Скачайте архив заново.'
    }
    $sidecarPath = $packagePath + '.sha256'
    Assert-TankSessionRegularPath $sidecarPath
    if ((Get-Item -LiteralPath $sidecarPath).Length -gt 512) { throw 'Некорректный файл SHA-256.' }
    $sidecar = (Get-Content -LiteralPath $sidecarPath -Raw -Encoding ASCII).Trim()
    if ($sidecar -cne ($manifest.sha256.ToLowerInvariant() + '  ' + $manifest.package)) {
        throw 'Файл контрольной суммы отличается от manifest.json.'
    }
    $expected = @{}
    foreach ($member in @($manifest.members)) {
        if ($expected.ContainsKey($member.path) -or $member.sha256 -notmatch '^[0-9a-fA-F]{64}$' -or
            $member.size -lt 1 -or $member.size -gt 2097152) { throw 'Некорректный список файлов .mtmod.' }
        $expected[$member.path] = $member
    }
    if ($expected.Count -lt 8 -or $expected.Count -gt 128) { throw 'Некорректное число файлов .mtmod.' }
    $mandatory = @(
        'meta.xml',
        'res/scripts/client/gui/mods/mod_tanksession_analytics.pyc',
        'res/scripts/client/gui/mods/tanksession_analytics/__init__.pyc',
        'res/scripts/client/gui/mods/tanksession_analytics/game.pyc',
        'res/scripts/client/gui/mods/tanksession_analytics/core.pyc',
        'res/scripts/client/gui/mods/tanksession_analytics/economy.pyc',
        'res/scripts/client/gui/mods/tanksession_analytics/storage.pyc',
        'res/scripts/client/gui/mods/tanksession_analytics/vehicles.pyc',
        'res/gui/gameface/mods/tanksession/Analytics.html',
        'res/gui/gameface/mods/tanksession/app.js',
        'res/gui/gameface/mods/tanksession/app.css',
        'res/gui/gameface/mods/tanksession/THIRD_PARTY_LICENSES.txt',
        'res/mods/configs/res_map/ru.tanksession.analytics.json'
    )
    foreach ($name in $mandatory) {
        if (-not $expected.ContainsKey($name)) { throw "Нет обязательного файла $name" }
    }
    $archive = [IO.Compression.ZipFile]::OpenRead($packagePath)
    try {
        if ($archive.Entries.Count -ne $expected.Count) { throw 'Состав .mtmod отличается от manifest.json.' }
        $seen = @{}
        [long]$expandedSize = 0
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName
            if ($seen.ContainsKey($name) -or -not $expected.ContainsKey($name) -or
                $name.Contains('\') -or $name.Contains(':') -or
                $name -match '(^|/)(\.|\.\.|)(/|$)' -or $name.StartsWith('/')) {
                throw 'Повторяющийся или небезопасный путь в .mtmod.'
            }
            $allowed = ($mandatory -ccontains $name) -or
                ($name -cmatch '^res/scripts/client/gui/mods/tanksession_analytics/[a-z_]+\.pyc$')
            if (-not $allowed) { throw "Посторонний файл в .mtmod: $name" }
            $seen[$name] = $true
            $expandedSize += $entry.Length
            if ($entry.Length -gt 2097152 -or $entry.Length -ne $expected[$name].size -or
                $entry.CompressedLength -ne $entry.Length -or $expandedSize -gt 16777216) {
                throw 'Неподдерживаемое сжатие или размер внутри .mtmod.'
            }
            $inputStream = $entry.Open()
            $memory = New-Object IO.MemoryStream
            try {
                $inputStream.CopyTo($memory)
                $bytes = $memory.ToArray()
                $hasher = [Security.Cryptography.SHA256]::Create()
                try { $hash = [BitConverter]::ToString($hasher.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant() }
                finally { $hasher.Dispose() }
                if ($hash -cne $expected[$name].sha256.ToLowerInvariant()) { throw 'Повреждён файл внутри .mtmod.' }
                if ($name.EndsWith('.pyc') -and ($bytes.Length -le 8 -or
                    $bytes[0] -ne 3 -or $bytes[1] -ne 243 -or $bytes[2] -ne 13 -or $bytes[3] -ne 10 -or $bytes[8] -ne 99)) {
                    throw 'Пакет содержит неподдерживаемый Python-байткод.'
                }
                if ($name -ceq 'meta.xml') {
                    $xmlSettings = New-Object Xml.XmlReaderSettings
                    $xmlSettings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
                    $xmlSettings.XmlResolver = $null
                    $textReader = New-Object IO.StringReader ([Text.Encoding]::UTF8.GetString($bytes))
                    $xmlReader = [Xml.XmlReader]::Create($textReader, $xmlSettings)
                    try {
                        $metadata = New-Object Xml.XmlDocument
                        $metadata.XmlResolver = $null
                        $metadata.Load($xmlReader)
                        # The PowerShell XML adapter exposes child elements as
                        # properties: <name> shadows XmlElement.Name. Call the
                        # CLR getters and XPath methods explicitly instead.
                        $documentRoot = $metadata.get_DocumentElement()
                        if ($null -eq $documentRoot -or $documentRoot.get_Name() -cne 'root') {
                            throw 'Метаданные .mtmod не совпадают с manifest.json: ожидается корневой элемент root.'
                        }
                        $idNode = $documentRoot.SelectSingleNode('id')
                        $versionNode = $documentRoot.SelectSingleNode('version')
                        if ($null -eq $idNode -or $null -eq $versionNode -or
                            $idNode.get_InnerText() -cne $manifest.id -or
                            $versionNode.get_InnerText() -cne $manifest.version) {
                            throw 'Метаданные .mtmod не совпадают с manifest.json.'
                        }
                    } finally { $xmlReader.Dispose(); $textReader.Dispose() }
                }
            } finally { $inputStream.Dispose(); $memory.Dispose() }
        }
    } finally { $archive.Dispose() }
    return $manifest
}

function Get-TankSessionGameRoot([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Container)) {
        throw 'Укажите существующую папку установленной игры.'
    }
    Assert-TankSessionRegularPath $Path
    $root = (Get-Item -LiteralPath $Path).FullName
    $mods = Join-Path $root 'mods'
    if (-not (Test-Path -LiteralPath $mods -PathType Container)) { throw 'В указанной папке игры нет каталога mods.' }
    Assert-TankSessionRegularPath $mods
    foreach ($name in @('WorldOfTanks.exe', 'Tanki.exe', 'win64\WorldOfTanks.exe', 'win32\WorldOfTanks.exe')) {
        if (Test-Path -LiteralPath (Join-Path $root $name) -PathType Leaf) { return $root }
    }
    throw 'В указанной папке не найден исполняемый файл игры.'
}

function Get-TankSessionClientFolder([string]$Path, [string]$Version) {
    $root = Get-TankSessionGameRoot $Path
    if ($Version -cnotmatch '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$') {
        throw 'Выберите точную версию клиента из папки mods.'
    }
    $destination = Join-Path (Join-Path $root 'mods') $Version
    if (-not (Test-Path -LiteralPath $destination -PathType Container)) {
        throw "Нет папки mods\$Version. Уточните путь к игре и версию клиента."
    }
    Assert-TankSessionRegularPath $destination
    return $destination
}

function Get-TankSessionDestination([string]$Path, [string]$Version, $Manifest) {
    $destination = Get-TankSessionClientFolder $Path $Version
    if (@($Manifest.client_versions) -cnotcontains $Version) {
        throw "Этот пакет не предназначен для клиента $Version. Нажмите «Проверить обновления» в менеджере."
    }
    return $destination
}

function Get-TankSessionOpenWGPin {
    # Reviewed Lesta artifact. New tags are advisory until their bytes and client compatibility are checked.
    return [PSCustomObject]@{
        Client = '1.47.0.0'; Version = '1.2.2'; Name = 'net.openwg.gameface_1.2.2.mtmod'
        Length = 48445; Hash = '2bb65f28663e3ab34b5a1102a1bbd1f6e17a65e1f6a898a8645c4ab732b50184'
        PackageUrl = 'https://gitlab.com/api/v4/projects/68695173/uploads/43577d5bab856523c1b7a6dcada27f23/net.openwg.gameface_1.2.2.mtmod'
        ReleasesUrl = 'https://gitlab.com/api/v4/projects/68695173/releases?per_page=1'
    }
}

function Get-TankSessionOpenWGRelease {
    $pin = Get-TankSessionOpenWGPin
    $temp = Join-Path ([IO.Path]::GetTempPath()) ('tanksession-openwg-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        Receive-TankSessionFile $pin.ReleasesUrl $temp 262144 $null 'Выпуски OpenWG' $true -OpenWG
        $releases = @((Get-Content -LiteralPath $temp -Raw -Encoding UTF8 | ConvertFrom-Json))
        if ($releases.Count -ne 1 -or $releases[0].tag_name -cnotmatch '^v([0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5})(?:-[a-zA-Z0-9.-]{1,24})?$') {
            throw 'Не удалось распознать версию в ответе OpenWG.'
        }
        $version = $releases[0].tag_name.Substring(1)
        $message = "Последний выпуск OpenWG: $version. Для клиента $($pin.Client) проверен $($pin.Version)."
        return [PSCustomObject]@{ Version = $version; Message = $message }
    } finally { [IO.File]::Delete($temp) }
}

function Test-TankSessionOpenWGFile($File, $Pin) {
    return ($File -is [IO.FileInfo] -and $File.Name -ceq $Pin.Name -and
        ($File.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0 -and
        $File.Length -eq $Pin.Length -and (Get-TankSessionHash $File.FullName) -ceq $Pin.Hash)
}

function Get-TankSessionGamefaceStatus([string]$Destination) {
    $pin = Get-TankSessionOpenWGPin
    $version = [IO.Path]::GetFileName($Destination)
    $supported = $version -ceq $pin.Client
    $files = @(Get-ChildItem -LiteralPath $Destination -Force -Filter 'net.openwg.gameface_*.mtmod')
    $verified = $false
    if ($files.Count -eq 0) {
        $state = 'missing'
        $message = "В mods\$version отсутствует OpenWG Gameface."
        if ($supported) { $message += " Для F8 можно установить проверенный $($pin.Version)." }
        else { $message += ' Подберите совместимый пакет для «Мира танков» у автора.' }
    } elseif ($files.Count -gt 1) {
        $state = 'multiple'
        $message = "В mods\$version найдено несколько пакетов OpenWG Gameface. Выберите совместимый пакет вручную."
    } else {
        $state = 'present'
        $verified = $supported -and (Test-TankSessionOpenWGFile $files[0] $pin)
        $message = "В mods\$version найден $($files[0].Name). "
        if ($verified) { $message += 'Версия клиента и SHA-256 загрузчика сверены. Открытие F8 проверяется в ангаре.' }
        else { $message += 'Совпадение с проверенной для этого клиента сборкой не подтверждено. Проверьте версию и файл.' }
    }
    return [PSCustomObject]@{ State = $state; Message = $message; Verified = $verified; CanInstall = ($supported -and $state -eq 'missing') }
}

function Open-TankSessionRepairLock([string]$GameRoot) {
    Assert-TankSessionGameStopped
    $path = Join-Path (Join-Path $GameRoot 'mods') '.tanksession-install.lock'
    if (Test-Path -LiteralPath $path) { Assert-TankSessionRegularPath $path }
    try { return [IO.File]::Open($path, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { throw 'Другая операция TankSession уже работает или нет доступа к папке mods.' }
}

function Install-TankSessionOpenWG([string]$GameRoot, [string]$ClientVersion, [scriptblock]$Progress = $null, [string]$ClientSelection = '') {
    $destination = Get-TankSessionClientFolder $GameRoot $ClientVersion
    $pin = Get-TankSessionOpenWGPin
    if ($ClientVersion -cne $pin.Client) { throw 'Для выбранного клиента нет проверенной версии OpenWG.' }
    $lock = Open-TankSessionRepairLock $GameRoot
    $staged = Join-Path $destination ('.openwg-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        if ($ClientSelection) { $null = Get-TankSessionClientSelection $GameRoot $ClientVersion $ClientSelection }
        $status = Get-TankSessionGamefaceStatus $destination
        if ($status.Verified) { return $status }
        if (-not $status.CanInstall) { throw $status.Message }
        $mods = (Get-Item -LiteralPath $destination).Parent
        $found = $false
        foreach ($dir in Get-ChildItem -LiteralPath $mods.FullName -Directory) {
            if ($dir.Name -cnotmatch '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' -or
                ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            $candidate = Join-Path $dir.FullName $pin.Name
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                if (Test-TankSessionOpenWGFile (Get-Item -LiteralPath $candidate -Force) $pin) {
                    [IO.File]::Copy($candidate, $staged, $false)
                    $found = $true
                    break
                }
            }
        }
        if (-not $found) { Receive-TankSessionFile $pin.PackageUrl $staged $pin.Length $Progress 'Загрузка OpenWG' $false -OpenWG }
        if ((Get-Item -LiteralPath $staged -Force).Length -ne $pin.Length -or (Get-TankSessionHash $staged) -cne $pin.Hash) {
            throw 'Проверка размера или SHA-256 OpenWG не прошла.'
        }
        Assert-TankSessionGameStopped
        if ($ClientSelection) { $null = Get-TankSessionClientSelection $GameRoot $ClientVersion $ClientSelection }
        $status = Get-TankSessionGamefaceStatus $destination
        if (-not $status.CanInstall) { throw 'Содержимое папки OpenWG изменилось во время подготовки.' }
        # Atomic no-overwrite on the same volume. Existing third-party packages are never removed.
        [IO.File]::Move($staged, (Join-Path $destination $pin.Name))
        return Get-TankSessionGamefaceStatus $destination
    } finally {
        try { [IO.File]::Delete($staged) } finally { $lock.Dispose() }
    }
}

function Test-TankSessionSettingsJson([string]$Json) {
    # The .NET JSON/XML reader accepts trailing commas and malformed numeric tokens.
    # Check JSON syntax before using its lossless representation for the actual edit.
    $pattern = '(?<string>"(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*")|(?<value>true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)|(?<punct>[\[\]{},:])|[ \n\r\t]+'
    $shape = New-Object Text.StringBuilder
    $offset = 0
    foreach ($token in [regex]::Matches($Json, $pattern)) {
        if ($token.Index -ne $offset) { return $false }
        $offset += $token.Length
        if ($token.Groups['string'].Success) { $null = $shape.Append('S') }
        elseif ($token.Groups['value'].Success) { $null = $shape.Append('V') }
        elseif ($token.Groups['punct'].Success) { $null = $shape.Append($token.Value) }
    }
    if ($offset -ne $Json.Length) { return $false }
    $level = $shape.ToString()
    if (-not $level.StartsWith('{')) { return $false }
    # Collapse complete innermost objects / arrays. Only one root value can remain.
    $container = '\{(?:S:[SV](?:,S:[SV])*)?\}|\[(?:[SV](?:,[SV])*)?\]'
    while ($level.Length -gt 1) {
        $next = [regex]::Replace($level, $container, 'V')
        if ($level -ceq $next) { return $false }
        $level = $next
    }
    return $level -ceq 'V'
}

function Read-TankSessionF8Setting([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) {
        return [PSCustomObject]@{ State = 'missing'; Document = $null; Hash = $null }
    }
    Assert-TankSessionRegularPath $Path
    try {
        $file = Get-Item -LiteralPath $Path -Force
        if ($file -isnot [IO.FileInfo] -or $file.Length -gt 4096) { throw 'size' }
        $raw = [IO.File]::ReadAllBytes($Path)
        if ($raw.Length -gt 4096) { throw 'size' }
        $utf8 = New-Object Text.UTF8Encoding $false, $true
        $json = $utf8.GetString($raw)
        if ($json.Length -gt 0 -and $json[0] -eq [char]0xFEFF) { $json = $json.Substring(1) }
        if (-not (Test-TankSessionSettingsJson $json)) { throw 'json' }
        # .NET's JSON/XML mapping preserves nested fields, numeric literals and ISO strings on PS 5.1 and 7.
        $reader = [Runtime.Serialization.Json.JsonReaderWriterFactory]::CreateJsonReader($utf8.GetBytes($json), [Xml.XmlDictionaryReaderQuotas]::Max)
        try {
            $doc = New-Object Xml.XmlDocument
            $doc.XmlResolver = $null
            $doc.Load($reader)
        } finally { $reader.Dispose() }
        $nodes = $doc.SelectNodes('/root/experimental_gameface_ui')
        if ($nodes.Count -gt 1 -or ($nodes.Count -eq 1 -and $nodes[0].GetAttribute('type') -cne 'boolean')) { throw 'type' }
        $enabled = $nodes.Count -eq 1 -and $nodes[0].get_InnerText() -ceq 'true'
        $hasher = [Security.Cryptography.SHA256]::Create()
        try { $hash = [BitConverter]::ToString($hasher.ComputeHash($raw)).Replace('-','').ToLowerInvariant() }
        finally { $hasher.Dispose() }
        return [PSCustomObject]@{ State = $(if ($enabled) { 'on' } else { 'off' }); Document = $doc; Hash = $hash }
    } catch { return [PSCustomObject]@{ State = 'invalid'; Document = $null; Hash = $null } }
}

function Enable-TankSessionF8([string]$GameRoot, [string]$ClientVersion = '', [string]$ClientSelection = '') {
    $root = Get-TankSessionGameRoot $GameRoot
    $lock = Open-TankSessionRepairLock $root
    $staged = $null
    try {
        if ($ClientSelection) { $null = Get-TankSessionClientSelection $root $ClientVersion $ClientSelection }
        $config = Get-TankSessionDataRoot $root
        $path = Join-Path $config 'settings.json'
        $setting = Read-TankSessionF8Setting $path
        if ($setting.State -eq 'on') { return [PSCustomObject]@{ Message = 'F8 уже включена в settings.json.' } }
        if ($setting.State -eq 'invalid') { throw 'Проверьте формат settings.json и размер до 4096 байт. Исправление остановлено.' }
        $backup = $null
        if ($setting.State -eq 'missing') {
            $bytes = [Text.Encoding]::UTF8.GetBytes('{"experimental_gameface_ui":true}')
        } else {
            $doc = $setting.Document
            $node = $doc.SelectSingleNode('/root/experimental_gameface_ui')
            if ($null -eq $node) {
                $node = $doc.CreateElement('experimental_gameface_ui')
                $node.SetAttribute('type', 'boolean')
                $null = $doc.get_DocumentElement().AppendChild($node)
            }
            $node.set_InnerText('true')
            $buffer = New-Object IO.MemoryStream
            try {
                $writer = [Runtime.Serialization.Json.JsonReaderWriterFactory]::CreateJsonWriter($buffer, [Text.Encoding]::UTF8, $false)
                try { $doc.WriteTo($writer); $writer.Flush() } finally { $writer.Dispose() }
                $bytes = $buffer.ToArray()
            } finally { $buffer.Dispose() }
            if ($bytes.Length -gt 4096) { throw 'Файл с включённым F8 превышает ограничение игры в 4096 байт.' }
            $backup = (New-TankSessionBackupPath $root 'data') + '.zip'
            $null = Write-TankSessionHistorySnapshot $root $backup
        }
        Assert-TankSessionGameStopped
        $null = [IO.Directory]::CreateDirectory($config)
        Assert-TankSessionRegularPath $config
        $staged = Join-Path $config ('.f8-' + [guid]::NewGuid().ToString('N') + '.tmp')
        [IO.File]::WriteAllBytes($staged, $bytes)
        if ((Read-TankSessionF8Setting $staged).State -ne 'on') { throw 'Не удалось проверить новую настройку F8.' }
        Assert-TankSessionGameStopped
        if ($ClientSelection) { $null = Get-TankSessionClientSelection $root $ClientVersion $ClientSelection }
        if ($null -eq $setting.Hash) { [IO.File]::Move($staged, $path) }
        else {
            Assert-TankSessionRegularPath $path
            if ((Get-TankSessionHash $path) -cne $setting.Hash) { throw 'settings.json изменился во время операции.' }
            [IO.File]::Replace($staged, $path, [NullString]::Value)
        }
        return [PSCustomObject]@{ Message = 'Окно F8 включено. Запустите игру и нажмите F8 в ангаре.'; Backup = $backup }
    } finally {
        try { if ($staged) { [IO.File]::Delete($staged) } } finally { $lock.Dispose() }
    }
}

function Get-TankSessionF8Log([string]$GameRoot) {
    $file = @('python.log', 'win64/python.log', 'win32/python.log') | ForEach-Object {
        $path = Join-Path $GameRoot $_
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            Assert-TankSessionRegularPath $path
            Get-Item -LiteralPath $path
        }
    } | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    if (-not $file) { return 'Журнал python.log отсутствует.' }
    $stream = [IO.File]::Open($file.FullName, 'Open', 'Read', [IO.FileShare]::ReadWrite)
    try {
        $offset = [Math]::Max(0L, $stream.Length - 262144L)
        $null = $stream.Seek($offset, 'Begin')
        $buffer = New-Object byte[] 262144
        $count = 0
        while ($count -lt $buffer.Length) {
            $read = $stream.Read($buffer, $count, $buffer.Length - $count)
            if ($read -eq 0) { break }
            $count += $read
        }
    } finally { $stream.Dispose() }
    $summary = 'Сообщения о запуске F8 в конце журнала отсутствуют.'
    foreach ($line in [Text.Encoding]::UTF8.GetString($buffer, 0, $count).Split([char]10)) {
        # Only fixed messages can leave the log. A later startup resets an earlier session's result.
        switch -Regex ($line) {
            '\[TankSession\] Started;' { $summary = 'Мод запустился. Подтверждение готовности F8 отсутствует.' }
            '\[TankSession\] Gameface: hangar capability unavailable' { $summary = 'Клиент не предоставил событие ангара для открытия F8.' }
            '\[TankSession\] Optional Gameface startup failed:' { $summary = 'Ошибка запуска окна F8.' }
            '\[TankSession\] Startup failed:' { $summary = 'Ошибка запуска TankSession.' }
            '\[TankSession\] Gameface: optional loader unavailable' { $summary = 'Мод сообщил, что загрузчик OpenWG недоступен.' }
            '\[TankSession\] Gameface: window capability unavailable' { $summary = 'Загрузчик не смог зарегистрировать ресурсы окна.' }
            '\[TankSession\] Gameface: experimental hangar window available on F8' { $summary = 'Мод зарегистрировал окно F8.' }
            '\[TankSession\] Gameface: window could not be opened' { $summary = 'Мод сообщил об ошибке открытия окна F8.' }
            '\[TankSession\] Gameface: snapshot delivery failed' { $summary = 'Не удалось передать данные в окно F8.' }
        }
    }
    return ('Последний python.log (' + $file.LastWriteTime.ToString('yyyy-MM-dd HH:mm') + '): ' + $summary)
}

function Get-TankSessionPackageStatus([string]$Destination, [string]$ClientVersion, $Manifest) {
    $package = @(Get-ChildItem -LiteralPath $destination -Force -Filter 'ru.tanksession.analytics_*.mtmod')
    $matchesBundle = $false
    if ($package.Count -eq 0) { $packageInfo = 'Пакет TankSession отсутствует. Установите мод.' }
    elseif ($package.Count -gt 1) { $packageInfo = 'В выбранной папке несколько пакетов TankSession.' }
    else {
        Assert-TankSessionRegularPath $package[0].FullName
        $hash = $(if ($package[0] -is [IO.FileInfo] -and $package[0].Length -le 16777216) { Get-TankSessionHash $package[0].FullName })
        $matchesBundle = $package[0].Name -ceq $Manifest.package -and $ClientVersion -cin @($Manifest.client_versions) -and $hash -ceq $Manifest.sha256
        $packageInfo = "Пакет: $($package[0].Name). SHA-256: $hash. " + $(if ($matchesBundle) { 'Совпадает с пакетом менеджера.' } else { 'Отличается от пакета менеджера.' })
    }
    return [PSCustomObject]@{ Count = $package.Count; Matches = $matchesBundle; Message = $packageInfo }
}

function Get-TankSessionF8Diagnosis([string]$GameRoot, [string]$ClientVersion, $Manifest) {
    $destination = Get-TankSessionClientFolder $GameRoot $ClientVersion
    $status = Get-TankSessionGamefaceStatus $destination
    $installed = Get-TankSessionPackageStatus $destination $ClientVersion $Manifest
    $setting = Read-TankSessionF8Setting (Join-Path (Get-TankSessionDataRoot $GameRoot) 'settings.json')
    $settingsInfo = switch ($setting.State) {
        'on' { 'Окно F8 включено.' }
        'off' { 'Окно F8 выключено в settings.json.' }
        'missing' { 'settings.json отсутствует. Окно F8 по умолчанию выключено.' }
        'invalid' { 'Проверьте формат settings.json и размер до 4096 байт.' }
    }
    try { $log = Get-TankSessionF8Log $GameRoot } catch { $log = 'Чтение последнего python.log недоступно.' }
    return [PSCustomObject]@{
        Message = (@($installed.Message, $status.Message, $settingsInfo, $log) -join [Environment]::NewLine)
        Gameface = $status; PackageMatches = $installed.Matches; CanEnable = $setting.State -in @('off','missing')
    }
}

function Install-TankSessionBundle([string]$Directory, [string]$Path, [string]$Version, [bool]$ValidateOnly = $false,
                                   [scriptblock]$BeforeInstall = $null, [scriptblock]$AfterInstall = $null, $CallbackContext = $null) {
    $manifest = Read-TankSessionBundle $Directory
    $destination = Get-TankSessionDestination $Path $Version $manifest
    if (Test-Path -LiteralPath (Join-Path $destination $manifest.package) -PathType Container) {
        throw 'На месте пакета находится каталог. Уберите конфликт имён перед установкой.'
    }
    Assert-TankSessionGameStopped
    $oldPackages = @(Get-ChildItem -LiteralPath $destination -File | Where-Object {
        $_.Name -cmatch '^ru\.tanksession\.analytics_[0-9A-Za-z._-]+\.mtmod$'
    })
    foreach ($old in $oldPackages) { Assert-TankSessionRegularPath $old.FullName }
    $gameface = Get-TankSessionGamefaceStatus $destination
    if ($ValidateOnly) {
        return [PSCustomObject]@{ Status = 'checked'; Version = $manifest.version; ExistingPackages = $oldPackages.Count; Backup = $null; Gameface = $gameface }
    }
    $mods = (Get-Item -LiteralPath $destination).Parent.FullName
    $lockPath = Join-Path $mods '.tanksession-install.lock'
    if (Test-Path -LiteralPath $lockPath) { Assert-TankSessionRegularPath $lockPath }
    $lock = $null
    $temporary = Join-Path $destination ('.tanksession-' + [Guid]::NewGuid().ToString('N') + '.pending')
    $target = Join-Path $destination $manifest.package
    $backupPath = $null
    $backups = @()
    $installed = $false
    $historyBackup = $null
    try {
        try { $lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
        catch { throw 'Другой установщик уже работает или нет доступа к папке mods.' }
        # Rescan after taking the lock, before creating the backup transaction.
        $oldPackages = @(Get-ChildItem -LiteralPath $destination -File | Where-Object {
            $_.Name -cmatch '^ru\.tanksession\.analytics_[0-9A-Za-z._-]+\.mtmod$'
        })
        foreach ($old in $oldPackages) { Assert-TankSessionRegularPath $old.FullName }
        # The updater checks downgrade/concurrent-manager state after taking the
        # same lock as package replacement. Only trusted, already loaded code
        # supplies these callbacks; downloaded scripts are never dot-sourced.
        if ($null -ne $BeforeInstall) { $null = & $BeforeInstall $manifest $destination $CallbackContext }
        if (@(Get-TankSessionDataFiles (Get-TankSessionDataRoot $Path)).Count -gt 0) {
            $historyBackup = (New-TankSessionBackupPath $Path 'data') + '.zip'
            $null = Write-TankSessionHistorySnapshot $Path $historyBackup
        }
        Copy-Item -LiteralPath (Join-Path $Directory $manifest.package) -Destination $temporary
        if ((Get-TankSessionHash $temporary) -cne $manifest.sha256.ToLowerInvariant()) { throw 'Ошибка проверки временной копии.' }
        if ($oldPackages.Count -gt 0) {
            $backupRoot = Join-Path $mods 'tanksession_backups'
            if (Test-Path -LiteralPath $backupRoot) { Assert-TankSessionRegularPath $backupRoot }
            $backupPath = Join-Path $backupRoot ($Version + '-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path $backupPath
            foreach ($old in $oldPackages) {
                $oldHash = Get-TankSessionHash $old.FullName
                $copy = Join-Path $backupPath $old.Name
                Copy-Item -LiteralPath $old.FullName -Destination $copy
                if ((Get-TankSessionHash $copy) -cne $oldHash) { throw 'Ошибка проверки резервной копии.' }
                $backups += [PSCustomObject]@{ Original = $old.FullName; Copy = $copy; Hash = $oldHash }
            }
            $backupManifest = @{ schema = 1; kind = 'tanksession-packages'; client_version = $Version;
                files = @($backups | ForEach-Object { @{ name = [IO.Path]::GetFileName($_.Copy); sha256 = $_.Hash } }) }
            [IO.File]::WriteAllText((Join-Path $backupPath 'backup-manifest.json'),
                ($backupManifest | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
        }
        Assert-TankSessionGameStopped
        foreach ($backup in $backups) {
            if ((Get-TankSessionHash $backup.Original) -cne $backup.Hash) { throw 'Старый пакет изменился во время установки.' }
            Remove-Item -LiteralPath $backup.Original
        }
        Move-Item -LiteralPath $temporary -Destination $target
        $installed = $true
        if ((Get-TankSessionHash $target) -cne $manifest.sha256.ToLowerInvariant()) { throw 'Ошибка итоговой проверки.' }
        # Switching the manager pointer is the last operation. A failed switch
        # is handled by the same package rollback as any installation failure.
        if ($null -ne $AfterInstall) { $null = & $AfterInstall $manifest $destination $CallbackContext }
        return [PSCustomObject]@{ Status = 'installed'; Version = $manifest.version; ExistingPackages = $oldPackages.Count; Backup = $backupPath; HistoryBackup = $historyBackup; Gameface = $gameface }
    } catch {
        $originalError = $_
        $rollbackErrors = @()
        if ($installed -and (Test-Path -LiteralPath $target)) {
            try { Remove-Item -LiteralPath $target } catch { $rollbackErrors += 'Не удалось удалить новый пакет.' }
        }
        foreach ($backup in $backups) {
            try {
                if (-not (Test-Path -LiteralPath $backup.Original)) {
                    Copy-Item -LiteralPath $backup.Copy -Destination $backup.Original
                }
                if ((Get-TankSessionHash $backup.Original) -cne $backup.Hash) { throw 'Неполный откат.' }
            } catch { $rollbackErrors += 'Не удалось восстановить ' + [IO.Path]::GetFileName($backup.Original) }
        }
        if ($rollbackErrors.Count -gt 0) {
            throw ($originalError.Exception.Message + ' Откат требует внимания: ' + ($rollbackErrors -join ' ') + ' Резервная копия: ' + $backupPath)
        }
        throw $originalError
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
        if ($null -ne $lock) { $lock.Dispose() }
    }
}

function Invoke-TankSessionInstaller {
    try {
        if ([string]::IsNullOrWhiteSpace($GamePath)) { $script:GamePath = (Read-Host 'Полный путь к игре, например C:\Games\Tanki').Trim().Trim('"') }
        if ([string]::IsNullOrWhiteSpace($ClientVersion)) { $script:ClientVersion = (Read-Host 'Версия клиента — имя папки внутри mods, например 1.47.0.0').Trim() }
        $result = Install-TankSessionBundle $PSScriptRoot $GamePath $ClientVersion ([bool]$CheckOnly)
        if ($result.Status -eq 'checked') { Write-Host 'Проверка выполнена. Файлы игры не изменены.' }
        else {
            Write-Host ('Установлен TankSession Analytics ' + $result.Version)
            Write-Host 'История, настройки и остальные моды сохранены.'
            if ($result.Backup) { Write-Host ('Предыдущие пакеты: ' + $result.Backup) }
            if ($result.HistoryBackup) { Write-Host ('Копия истории и настроек: ' + $result.HistoryBackup) }
        }
        Write-Host $result.Gameface.Message
        Write-Host 'Статус совместимости, Gameface и известные ограничения — в INSTALL_RU.md и RELEASE_NOTES_RU.md.'
        exit 0
    } catch {
        Write-Host ('Установка остановлена: ' + $_.Exception.Message) -ForegroundColor Red
        exit 1
    }
}

. (Join-Path $PSScriptRoot 'Data-TankSession.ps1')

# Dot-sourcing exposes pure checks/transaction functions for Windows CI.
if ($MyInvocation.InvocationName -ne '.') { Invoke-TankSessionInstaller }
