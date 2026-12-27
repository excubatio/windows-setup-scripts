#Requires -Version 7
# Unit tests for src/scripts/lib/Winget-Packages.ps1 — file parsing, the
# id|source syntax, idempotency, and the retry loop for exit 0x8A15002B-class
# failures (issue #44). `winget`, `Start-Sleep`, and `Update-SessionPath` are
# mocked so the tests stay hermetic and fast on any OS.

BeforeAll {
    . (Join-Path $PSScriptRoot '../../src/scripts/lib/Winget-Packages.ps1')

    # A function stub so Pester can Mock `winget` on hosts where the real
    # native command is not installed (Linux dev hosts); on Windows the
    # function shadows the native command inside tests only, and every test
    # installs its own Mock behavior before calling the lib.
    function winget {
        throw 'winget was called without a Mock in place'
    }
}

Describe 'Test-WingetInstalled' {
    BeforeEach {
        Mock Update-SessionPath { }
        Mock Start-Sleep { }
        $global:LASTEXITCODE = 0
    }

    It 'reports installed when the id appears in winget list output' {
        Mock winget { $global:LASTEXITCODE = 0; 'Git.Git 1.2.3' }
        Test-WingetInstalled -Id 'Git.Git' | Should -BeTrue
        Should -Invoke winget -ParameterFilter { $args -contains 'list' }
    }

    It 'reports not installed when the id is absent' {
        Mock winget { $global:LASTEXITCODE = 1; 'Some.Other.Id 1.2.3' }
        Test-WingetInstalled -Id 'Git.Git' | Should -BeFalse
    }
}

Describe 'Install-WingetPackage' {
    BeforeEach {
        Mock Update-SessionPath { }
        Mock Start-Sleep { }
        $global:LASTEXITCODE = 0
    }

    It 'skips the install entirely for an already-installed package' {
        Mock winget { $global:LASTEXITCODE = 0; 'Git.Git 1.2.3' }
        Install-WingetPackage -Id 'Git.Git'
        Should -Invoke winget -Exactly 0 -ParameterFilter { $args -contains 'install' }
        Should -Invoke Update-SessionPath -Exactly 1
    }

    It 'installs once on success' {
        Mock winget { $global:LASTEXITCODE = 0; '' }
        Install-WingetPackage -Id 'Git.Git'
        Should -Invoke winget -Exactly 1 -ParameterFilter { $args -contains 'install' }
    }

    It 'retries a failed install and stops at the first success (3 attempts)' {
        $attempts = 0
        Mock winget {
            $attempts++
            if ($attempts -lt 3) { $global:LASTEXITCODE = 1 } else { $global:LASTEXITCODE = 0 }
            ''
        }
        Install-WingetPackage -Id 'Git.Git'
        Should -Invoke winget -Exactly 3 -ParameterFilter { $args -contains 'install' }
    }

    It 'breaks immediately on the already-installed exit code (-1978335189)' {
        Mock winget { $global:LASTEXITCODE = -1978335189; '' }
        Install-WingetPackage -Id 'Git.Git'
        Should -Invoke winget -Exactly 1 -ParameterFilter { $args -contains 'install' }
    }

    It 'gives up after the third failed attempt' {
        Mock winget { $global:LASTEXITCODE = 1; '' }
        Install-WingetPackage -Id 'Git.Git'
        Should -Invoke winget -Exactly 3 -ParameterFilter { $args -contains 'install' }
    }

    It 'passes --force when -Force is set' {
        Mock winget { $global:LASTEXITCODE = 0; '' }
        Install-WingetPackage -Id 'Git.Git' -Force
        Should -Invoke winget -ParameterFilter { ($args -contains 'install') -and ($args -contains '--force') }
    }

    It 'passes -s with the source when one is given' {
        Mock winget { $global:LASTEXITCODE = 0; '' }
        Install-WingetPackage -Id 'Some.Id' -Source 'msstore'
        Should -Invoke winget -ParameterFilter { ($args -contains 'install') -and ($args -contains '-s') -and ($args -contains 'msstore') }
    }

    It 'sends the silent, non-interactive, agreement flags' {
        Mock winget { $global:LASTEXITCODE = 0; '' }
        Install-WingetPackage -Id 'Git.Git'
        Should -Invoke winget -ParameterFilter {
            ($args -contains '--silent') -and ($args -contains '--disable-interactivity') -and
                ($args -contains '--accept-package-agreements') -and ($args -contains '--accept-source-agreements')
        }
    }
}

Describe 'Get-PackagesFromFile' {
    BeforeEach {
        Mock Update-SessionPath { }
        Mock Start-Sleep { }
        $global:LASTEXITCODE = 0
    }

    It 'trims lines and drops comments and blanks' {
        $file = Join-Path (Get-PSDrive TestDrive).Root 'pkgs.txt'
        @('# comment', '', '   ', 'Git.Git  ', '  Some.Id') | Set-Content -LiteralPath $file
        Get-PackagesFromFile -PackagesFile $file | Should -Be @('Git.Git', 'Some.Id')
    }

    It 'returns an empty list for a missing file' {
        Get-PackagesFromFile -PackagesFile (Join-Path (Get-PSDrive TestDrive).Root 'nope.txt') | Should -Be @()
    }
}

Describe 'Install-WingetPackagesFromFile' {
    BeforeEach {
        Mock Update-SessionPath { }
        Mock Start-Sleep { }
        $global:LASTEXITCODE = 0
    }

    It 'parses the id|source syntax into -Id and -Source' {
        Mock winget { $global:LASTEXITCODE = 0; '' }
        $file = Join-Path (Get-PSDrive TestDrive).Root 'pkgs.txt'
        @('Git.Git|winget', 'Some.App|msstore') | Set-Content -LiteralPath $file
        Install-WingetPackagesFromFile -PackagesFile $file
        Should -Invoke winget -ParameterFilter { ($args -contains 'install') -and ($args -contains 'Git.Git') -and ($args -contains 'winget') }
        Should -Invoke winget -ParameterFilter { ($args -contains 'install') -and ($args -contains 'Some.App') -and ($args -contains 'msstore') }
    }

    It 'continues to the next package when one fails all attempts' {
        Mock winget { $global:LASTEXITCODE = 1; '' }
        $file = Join-Path (Get-PSDrive TestDrive).Root 'pkgs.txt'
        @('First.Id', 'Second.Id') | Set-Content -LiteralPath $file
        Install-WingetPackagesFromFile -PackagesFile $file
        Should -Invoke winget -Exactly 6 -ParameterFilter { $args -contains 'install' }
        Should -Invoke winget -ParameterFilter { $args -contains 'Second.Id' }
    }
}

Describe 'Install-WingetPackagesFromFiles' {
    BeforeEach {
        Mock Update-SessionPath { }
        Mock Start-Sleep { }
        $global:LASTEXITCODE = 0
    }

    It 'walks every file in order' {
        Mock winget { $global:LASTEXITCODE = 0; '' }
        $root = (Get-PSDrive TestDrive).Root
        $one = Join-Path $root 'one.txt'
        $two = Join-Path $root 'two.txt'
        'One.Id' | Set-Content -LiteralPath $one
        'Two.Id' | Set-Content -LiteralPath $two
        Install-WingetPackagesFromFiles -PackagesFiles @($one, $two)
        Should -Invoke winget -ParameterFilter { $args -contains 'One.Id' }
        Should -Invoke winget -ParameterFilter { $args -contains 'Two.Id' }
    }
}
