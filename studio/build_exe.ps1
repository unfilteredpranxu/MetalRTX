[CmdletBinding()]
param(
    [string]$Python = 'python',
    [string]$BuildSha,
    [switch]$RequireTools
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
Push-Location $repo
try {
    if (-not $BuildSha) {
        $BuildSha = git rev-parse HEAD
        if ($LASTEXITCODE -ne 0) { throw 'Could not read the current Git SHA.' }
    }
    if ($BuildSha -notmatch '^[0-9a-fA-F]{7,40}$') { throw 'Invalid build SHA.' }
    $shortSha = $BuildSha.Substring(0, 7).ToLowerInvariant()
    Set-Content -LiteralPath studio/_build_info.py -Encoding ascii -Value "BUILD_SHA = '$shortSha'"

    $work = Join-Path $repo 'build/studio-win'
    New-Item -Path $work -ItemType Directory -Force | Out-Null
    $dist = Join-Path $repo 'dist'
    $options = @(
        '--onefile', '--windowed', '--name', 'MetalRTX-Studio',
        '--noconfirm', '--paths', $repo,
        '--workpath', $work, '--specpath', $work, '--distpath', $dist
    )
    foreach ($tool in 'glslangValidator.exe', 'spirv-cross.exe', 'spirv-opt.exe') {
        $path = Join-Path $PSScriptRoot "bin/$tool"
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            $path = (Get-Command $tool -CommandType Application -ErrorAction SilentlyContinue |
                Select-Object -First 1).Source
        }
        if ($path) {
            $options += @('--add-binary', "$path;.")
        } elseif ($RequireTools -and $tool -ne 'spirv-opt.exe') {
            throw "Could not find $tool in studio/bin or PATH."
        } elseif ($tool -ne 'spirv-opt.exe') {
            Write-Warning "$tool will be resolved from PATH when Studio runs."
        }
    }

    # The Vulkan SDK's compiler binaries use the MSVC C++ runtime.
    foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
        $path = Join-Path $env:SystemRoot "System32/$dll"
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $options += @('--add-binary', "$path;.")
        }
    }
    $license = Join-Path $PSScriptRoot 'bin/Vulkan-SDK-LICENSE.txt'
    if (Test-Path -LiteralPath $license -PathType Leaf) {
        $options += @('--add-data', "$license;.")
    }

    & $Python -m PyInstaller @options (Join-Path $PSScriptRoot 'gui_app.py')
    if ($LASTEXITCODE -ne 0) { throw "PyInstaller failed with exit code $LASTEXITCODE." }
    $exe = Join-Path $dist 'MetalRTX-Studio.exe'
    @{
        sha = $shortSha
        built_at = [DateTime]::UtcNow.ToString('o')
        sha256 = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()
    } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dist 'version.json') -Encoding ascii
} finally {
    Pop-Location
}
