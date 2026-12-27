#Requires -Version 7
# Unit tests for src/scripts/lib/Path.ps1 — the PATH split/dedupe layer and
# the %VAR% expansion fix for literal %VAR% REG_EXPAND_SZ entries (issue #44).
# Windows-only scopes (Machine/User environment, the session merge) are
# skipped off-Windows; CI runs them on windows-latest.

BeforeAll {
    . (Join-Path $PSScriptRoot '../../src/scripts/lib/Path.ps1')
    $script:OriginalLocalAppData = $env:LOCALAPPDATA
    $script:OriginalAppData = $env:APPDATA
    $env:LOCALAPPDATA = Join-Path (Get-PSDrive TestDrive).Root 'localappdata'
    $env:APPDATA = Join-Path (Get-PSDrive TestDrive).Root 'appdata'
}

AfterAll {
    $env:LOCALAPPDATA = $script:OriginalLocalAppData
    $env:APPDATA = $script:OriginalAppData
}

Describe 'Get-PathEntries' {
    It 'splits on semicolons, trims, and drops empties' {
        Get-PathEntries -Value ' a ;b;; c ' | Should -Be @('a', 'b', 'c')
    }

    It 'returns an empty list for null, empty, and separator-only input' {
        Get-PathEntries -Value $null | Should -Be @()
        Get-PathEntries -Value '' | Should -Be @()
        Get-PathEntries -Value '  ;;  ' | Should -Be @()
    }
}

Describe 'Test-PathListContains' {
    It 'matches case-insensitively' {
        $list = [System.Collections.Generic.List[string]]::new()
        $list.Add('C:\Tools\Nvim')
        Test-PathListContains -List $list -Candidate 'c:\tools\nvim' | Should -BeTrue
    }

    It 'does not match a missing entry or an empty list' {
        $list = [System.Collections.Generic.List[string]]::new()
        $list.Add('C:\Tools\Nvim')
        Test-PathListContains -List $list -Candidate 'C:\Other' | Should -BeFalse
        Test-PathListContains -List ([System.Collections.Generic.List[string]]::new()) -Candidate 'C:\Tools' | Should -BeFalse
    }
}

Describe 'Expand-PathEnvRefs' {
    It 'leaves entries without percent references untouched' {
        Expand-PathEnvRefs -Entry 'C:\plain\path' | Should -Be 'C:\plain\path'
        Expand-PathEnvRefs -Entry '' | Should -Be ''
    }

    It 'keeps an unknown variable literal instead of dropping it' {
        Expand-PathEnvRefs -Entry '%NO_SUCH_VAR_424242%\bin' | Should -Be '%NO_SUCH_VAR_424242%\bin'
    }

    It 'expands a Machine-scope variable' -Skip:(-not $IsWindows) {
        $probe = 'PESTER_PATH_MACHINE_TEST'
        $original = [Environment]::GetEnvironmentVariable($probe, 'Machine')
        [Environment]::SetEnvironmentVariable($probe, 'machine-value', 'Machine')
        try {
            if ([Environment]::GetEnvironmentVariable($probe, 'Machine')) {
                Expand-PathEnvRefs -Entry "%$probe%\bin" | Should -Be 'machine-value\bin'
            }
            else {
                Set-ItResult -Skipped -Because 'the host cannot write Machine-scope variables'
            }
        }
        finally {
            [Environment]::SetEnvironmentVariable($probe, $original, 'Machine')
        }
    }

    It 'expands a User-scope variable when Machine has none' -Skip:(-not $IsWindows) {
        $probe = 'PESTER_PATH_USER_TEST'
        $original = [Environment]::GetEnvironmentVariable($probe, 'User')
        [Environment]::SetEnvironmentVariable($probe, 'user-value', 'User')
        try {
            Expand-PathEnvRefs -Entry "%$probe%\bin" | Should -Be 'user-value\bin'
        }
        finally {
            [Environment]::SetEnvironmentVariable($probe, $original, 'User')
        }
    }
}

Describe 'Update-SessionPath' {
    It 'merges the Machine and User scopes into the session PATH without duplicates or literal refs' -Skip:(-not $IsWindows) {
        Update-SessionPath
        $env:Path | Should -Not -BeNullOrEmpty
        $env:Path | Should -Not -Match '%[^%]+%'
        $parts = @(Get-PathEntries -Value $env:Path)
        ($parts | Select-Object -Unique).Count | Should -Be $parts.Count
    }
}
