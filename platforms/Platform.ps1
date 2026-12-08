#Requires -Version 7.0
<#
.SYNOPSIS
    Loads the OS-specific platform provider (Windows.ps1 or MacOS.ps1).
#>

Set-StrictMode -Version Latest

if ($IsWindows) {
    . (Join-Path $PSScriptRoot 'Windows.ps1')
}
elseif ($IsMacOS) {
    . (Join-Path $PSScriptRoot 'MacOS.ps1')
}
else {
    $osDesc = [System.Runtime.InteropServices.RuntimeInformation]::OSDescription
    throw "Unsupported operating system ($osDesc). APOD Desktop Background currently supports Windows and macOS."
}
