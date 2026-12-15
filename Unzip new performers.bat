<# : ---- Windows launcher part: double-click this file to run it ----
@echo off
title Unzip new performers
set "SCRIPT=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Invoke-Expression ([IO.File]::ReadAllText($env:SCRIPT))"
echo.
pause
exit /b
#>

# =====================================================================
#  Unzip new performers
#   1) Fixes old folders that were unzipped as Name\Name
#   2) Deletes duplicate performer folders (same files, any names / tree)
#   3) Unzips new zips from ZIPS into Performers, every file flat in the
#      performer folder - but skips a zip if a folder with the exact same
#      files already exists
# =====================================================================

$Src  = 'Y:\ZIPS'
$Dest = 'Y:\Performers'

# Set to $true to only SHOW what would happen (nothing deleted / unzipped)
$TestMode = $false

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$sha  = [Security.Cryptography.SHA256]::Create()
$Junk = @('.ds_store', 'thumbs.db', 'desktop.ini')

$cNew = 0; $cSkip = 0; $cDupeZip = 0; $cDeleted = 0; $cFixed = 0; $cFail = 0

if (-not (Test-Path -LiteralPath $Src)) {
    Write-Host "Can't find $Src - is the Y: drive connected?" -ForegroundColor Red
    return
}
if (-not (Test-Path -LiteralPath $Dest)) { New-Item -ItemType Directory -Path $Dest | Out-Null }
if ($TestMode) { Write-Host "*** TEST MODE - nothing will be changed ***`n" -ForegroundColor Cyan }

# ---------------------------------------------------------------- helpers
function Test-Junk([string]$relPath) {
    $p = $relPath -replace '\\', '/'
    if ($p -match '(^|/)__MACOSX/') { return $true }
    $leaf = ($p -split '/')[-1].ToLower()
    return ($Junk -contains $leaf)
}

function Get-UniquePath([string]$dir, [string]$fileName) {
    $base   = [IO.Path]::GetFileNameWithoutExtension($fileName)
    $ext    = [IO.Path]::GetExtension($fileName)
    $target = Join-Path $dir $fileName
    $n = 1
    while (Test-Path -LiteralPath $target) {
        $n++
        $target = Join-Path $dir "$base ($n)$ext"
    }
    return $target
}

function Get-StreamHash($stream) {
    return [BitConverter]::ToString($sha.ComputeHash($stream))
}

# The "real" files in a folder, at any depth, ignoring junk
function Get-RealFiles([string]$dir) {
    @(Get-ChildItem -LiteralPath $dir -Recurse -File -Force -ErrorAction SilentlyContinue |
        Where-Object { -not (Test-Junk $_.FullName.Substring($dir.Length)) })
}

# Fingerprint of a folder. Sizes are cheap; content hashes are only worked
# out when two folders have exactly the same set of file sizes.
function New-FolderRecord($dirItem) {
    $files = Get-RealFiles $dirItem.FullName
    [pscustomobject]@{
        Path    = $dirItem.FullName
        Name    = $dirItem.Name
        Created = $dirItem.CreationTime
        Files   = $files
        SizeSig = (@($files | ForEach-Object { $_.Length } | Sort-Object) -join ',')
        HashSig = $null
    }
}

function Get-HashSig($rec) {
    if ($null -eq $rec.HashSig) {
        $hashes = foreach ($f in $rec.Files) {
            $s = [IO.File]::OpenRead($f.FullName)
            try { Get-StreamHash $s } finally { $s.Dispose() }
        }
        $rec.HashSig = (@($hashes) | Sort-Object) -join ','
    }
    return $rec.HashSig
}

# Move every file from every subfolder straight into $dir, remove the
# emptied subfolders. Same-named files become "name (2).ext" etc.
function Invoke-Flatten([string]$dir) {
    Get-ChildItem -LiteralPath $dir -Recurse -Directory -Force -Filter '__MACOSX' -ErrorAction SilentlyContinue |
        Remove-Item -Recurse -Force
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Recurse -File -Force)) {
        if ($Junk -contains $f.Name.ToLower()) { Remove-Item -LiteralPath $f.FullName -Force; continue }
        if ($f.DirectoryName -ne $dir) {
            Move-Item -LiteralPath $f.FullName -Destination (Get-UniquePath $dir $f.Name)
        }
    }
    foreach ($sub in @(Get-ChildItem -LiteralPath $dir -Directory -Force)) {
        if (-not (Get-ChildItem -LiteralPath $sub.FullName -Recurse -File -Force)) {
            Remove-Item -LiteralPath $sub.FullName -Recurse -Force
        }
    }
}

# ------------------------------------------- 0) clean up interrupted runs
foreach ($d in @(Get-ChildItem -LiteralPath $Dest -Directory -Force -Filter '*.unzipping')) {
    if (-not $TestMode) { Remove-Item -LiteralPath $d.FullName -Recurse -Force }
}

# ------------------------------------------- 1) fix old Name\Name folders
foreach ($d in @(Get-ChildItem -LiteralPath $Dest -Directory -Force)) {
    if (Test-Path -LiteralPath (Join-Path $d.FullName $d.Name) -PathType Container) {
        try {
            if ($TestMode) { Write-Host "[TEST] Would fix double folder: $($d.Name)" }
            else { Invoke-Flatten $d.FullName; Write-Host "Fixed double folder: $($d.Name)" }
            $cFixed++
        } catch {
            Write-Host "Could not fix $($d.Name): $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

# ------------------------------------------- 2) delete duplicate folders
Write-Host "`nChecking Performers for duplicate folders..."
$bySize = @{}   # size fingerprint -> folders we are keeping
$folders = @(Get-ChildItem -LiteralPath $Dest -Directory -Force |
    Where-Object { $_.Name -notlike '*.unzipping' } |
    ForEach-Object { New-FolderRecord $_ } |
    Sort-Object Created)          # oldest first, so the oldest copy is kept

foreach ($r in $folders) {
    if ($r.Files.Count -eq 0) { continue }   # empty folders are never treated as duplicates
    $match = $null
    if ($bySize.ContainsKey($r.SizeSig)) {
        try {
            foreach ($k in $bySize[$r.SizeSig]) {
                if ((Get-HashSig $k) -eq (Get-HashSig $r)) { $match = $k; break }
            }
        } catch {
            Write-Host "Could not read files in $($r.Name): $($_.Exception.Message)" -ForegroundColor Red
            continue
        }
    }
    if ($match) {
        if ($TestMode) {
            Write-Host "[TEST] Would delete duplicate folder: $($r.Path)   (same files as $($match.Name))" -ForegroundColor Yellow
        } else {
            try {
                Remove-Item -LiteralPath $r.Path -Recurse -Force
                Write-Host "DELETED duplicate folder: $($r.Path)   (same files as $($match.Name))" -ForegroundColor Yellow
            } catch {
                Write-Host "Could not delete $($r.Path): $($_.Exception.Message)" -ForegroundColor Red
                continue
            }
        }
        $cDeleted++
    } else {
        if (-not $bySize.ContainsKey($r.SizeSig)) { $bySize[$r.SizeSig] = New-Object System.Collections.ArrayList }
        [void]$bySize[$r.SizeSig].Add($r)
    }
}

# ------------------------------------------- 3) unzip new zips
Write-Host "`nChecking ZIPS for new files..."
foreach ($zipFile in @(Get-ChildItem -LiteralPath $Src -Filter '*.zip' -File)) {
    $name   = $zipFile.BaseName
    $target = Join-Path $Dest $name
    $work   = "$target.unzipping"

    if (Test-Path -LiteralPath $target) { $cSkip++; continue }

    $zip = $null
    try {
        $zip = [IO.Compression.ZipFile]::OpenRead($zipFile.FullName)
        $entries = @($zip.Entries | Where-Object { $_.Name -ne '' -and -not (Test-Junk $_.FullName) })
        $sizeSig = (@($entries | ForEach-Object { $_.Length } | Sort-Object) -join ',')

        # Same files already in some folder? Then don't unzip it.
        $dupe = $null
        $hashSig = $null
        if ($entries.Count -gt 0 -and $bySize.ContainsKey($sizeSig)) {
            $hashes = foreach ($e in $entries) {
                $s = $e.Open()
                try { Get-StreamHash $s } finally { $s.Dispose() }
            }
            $hashSig = (@($hashes) | Sort-Object) -join ','
            foreach ($k in $bySize[$sizeSig]) {
                if ((Get-HashSig $k) -eq $hashSig) { $dupe = $k; break }
            }
        }
        if ($dupe) {
            Write-Host "NOT unzipped: $($zipFile.Name)   (same files already in folder $($dupe.Name))" -ForegroundColor Yellow
            $cDupeZip++
            continue
        }

        if ($TestMode) { Write-Host "[TEST] Would unzip: $($zipFile.Name)"; $cNew++; continue }

        # Unzip every file flat into a temporary folder, then rename it,
        # so an interrupted unzip never leaves a half-finished folder.
        if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
        New-Item -ItemType Directory -Path $work | Out-Null
        foreach ($e in $entries) {
            [IO.Compression.ZipFileExtensions]::ExtractToFile($e, (Get-UniquePath $work $e.Name))
        }
        Rename-Item -LiteralPath $work -NewName $name
        Write-Host "Unzipped: $($zipFile.Name)" -ForegroundColor Green
        $cNew++

        # Remember the new folder so later zips in this run are checked against it
        $rec = New-FolderRecord (Get-Item -LiteralPath $target)
        if ($hashSig) { $rec.HashSig = $hashSig }
        if ($rec.Files.Count -gt 0) {
            if (-not $bySize.ContainsKey($rec.SizeSig)) { $bySize[$rec.SizeSig] = New-Object System.Collections.ArrayList }
            [void]$bySize[$rec.SizeSig].Add($rec)
        }
    } catch {
        Write-Host "FAILED: $($zipFile.Name) - $($_.Exception.Message)" -ForegroundColor Red
        if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
        $cFail++
    } finally {
        if ($zip) { $zip.Dispose() }
    }
}

# ------------------------------------------- summary
Write-Host ""
Write-Host "Done."
Write-Host "  Unzipped:                    $cNew"
Write-Host "  Already there (same name):   $cSkip"
Write-Host "  Not unzipped (duplicate):    $cDupeZip"
Write-Host "  Duplicate folders deleted:   $cDeleted"
Write-Host "  Double folders fixed:        $cFixed"
Write-Host "  Failed:                      $cFail"
