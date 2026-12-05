$ErrorActionPreference = 'Stop'

$kitRoot = Split-Path -Parent $PSScriptRoot
$originalProfile = $env:USERPROFILE
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$fixture = Join-Path $testRoot 'kit'
$syncScript = Join-Path $fixture 'sync-agents.ps1'
$testProfile = Join-Path $testRoot 'profile'
$config = Join-Path $testProfile '.codex\config.toml'
$serverHeader = '(?m)^\[mcp_servers\.codegraph\]\r?$'
$utf8 = New-Object System.Text.UTF8Encoding($false)

try {
    # The entry point only needs the rule and MCP config to exercise global sync.
    New-Item -ItemType Directory -Path $fixture | Out-Null
    foreach ($item in 'sync-agents.ps1', 'rules', 'mcp') {
        Copy-Item -LiteralPath (Join-Path $kitRoot $item) -Destination $fixture -Recurse
    }
    $env:USERPROFILE = $testProfile
    & $syncScript
    if (-not (Test-Path -LiteralPath $config -PathType Leaf)) {
        throw 'First sync did not create Codex config.toml.'
    }
    $initial = [IO.File]::ReadAllText($config)
    if ([regex]::Matches($initial, $serverHeader).Count -ne 1 -or
        $initial -cnotmatch '(?m)^command = "codegraph"\r?$' -or
        $initial -cnotmatch '(?m)^args = \["serve", "--mcp"\]\r?$') {
        throw 'First sync did not register exactly one CodeGraph MCP server with the expected command.'
    }

    $hash = (Get-FileHash -LiteralPath $config).Hash
    & $syncScript
    if ((Get-FileHash -LiteralPath $config).Hash -ne $hash) {
        throw 'Repeated sync changed the Codex config.'
    }

    # Include UTF-8, a misleading comment, another server, and no final newline.
    $existing = '# [mcp_servers.codegraph]' + "`n" +
        ('# Caf' + [char]0xe9) + "`n" + 'model = "test-model"' + "`n" +
        '[mcp_servers.other]' + "`n" + 'command = "custom-tool"'
    [IO.File]::WriteAllText($config, $existing, $utf8)
    & $syncScript
    $updated = [IO.File]::ReadAllText($config)
    if (-not $updated.StartsWith($existing + "`n", [StringComparison]::Ordinal) -or
        [regex]::Matches($updated, $serverHeader).Count -ne 1) {
        throw 'Sync did not preserve the existing TOML and append exactly one server.'
    }

    $customRegistrations = @(
        "[ mcp_servers . 'codegraph' ] # custom server`ncommand = `"custom-codegraph`"",
        'mcp_servers.codegraph.command = "custom-codegraph"',
        "[mcp_servers]`ncodegraph = { command = `"custom-codegraph`" }"
    )
    foreach ($custom in $customRegistrations) {
        [IO.File]::WriteAllText($config, $custom, $utf8)
        $hash = (Get-FileHash -LiteralPath $config).Hash
        & $syncScript
        if ((Get-FileHash -LiteralPath $config).Hash -ne $hash) {
            throw 'Sync changed an existing custom CodeGraph registration.'
        }
    }

    [IO.File]::WriteAllText($config, 'mcp_servers = { other = { command = "custom-tool" } }', $utf8)
    $hash = (Get-FileHash -LiteralPath $config).Hash
    $rejectedInlineTable = $false
    try {
        & $syncScript
    } catch {
        if ($_.Exception.Message -notlike 'Cannot append CodeGraph to an inline mcp_servers value*') { throw }
        $rejectedInlineTable = $true
    }
    if (-not $rejectedInlineTable -or (Get-FileHash -LiteralPath $config).Hash -ne $hash) {
        throw 'Sync did not safely reject an inline mcp_servers table.'
    }
} finally {
    $env:USERPROFILE = $originalProfile
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}

Write-Host 'Codex MCP sync tests passed.'
