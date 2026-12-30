#Requires -Version 7
# Unit tests for src/scripts/lib/Dotfiles-Install.ps1 — `~` expansion, the
# XDG scope table, backup-then-symlink semantics, and manifest parsing
# (issue #44; near-direct port of ubuntu's dotfiles-install.bats cases).
# The sandbox lives in a temp directory outside Pester's TestDrive (which is
# wiped between tests): DOTFILES_HOME points the clone override at a fake
# checkout, so nothing touches the real $HOME or clone.

BeforeAll {
    . (Join-Path $PSScriptRoot '../../src/scripts/lib/Dotfiles-Install.ps1')

    $script:Sandbox = Join-Path ([IO.Path]::GetTempPath()) "dotfiles-install-tests-$PID"
    Remove-Item -LiteralPath $script:Sandbox -Recurse -Force -ErrorAction SilentlyContinue
    $script:Clone = Join-Path $script:Sandbox 'dotfiles'
    New-Item -ItemType Directory -Force -Path (Join-Path $script:Clone 'config/nvim') | Out-Null
    Set-Content -LiteralPath (Join-Path $script:Clone 'config/nvim/init.lua') -Value '-- test'

    $script:OriginalLocalAppData = $env:LOCALAPPDATA
    $script:OriginalAppData = $env:APPDATA
    $env:LOCALAPPDATA = Join-Path $script:Sandbox 'localappdata'
    $env:APPDATA = Join-Path $script:Sandbox 'appdata'
    $env:DOTFILES_HOME = $script:Clone
}

AfterAll {
    $env:LOCALAPPDATA = $script:OriginalLocalAppData
    $env:APPDATA = $script:OriginalAppData
    Remove-Item Env:\DOTFILES_HOME -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $script:Sandbox -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Expand-HomePath' {
    It 'expands a lone tilde to HOME' {
        Expand-HomePath -Path '~' | Should -Be $HOME
    }

    It 'expands ~/ and ~\ forms under HOME' {
        Expand-HomePath -Path '~/tools' | Should -Be (Join-Path $HOME 'tools')
        Expand-HomePath -Path '~\tools' | Should -Be (Join-Path $HOME 'tools')
    }

    It 'leaves plain paths untouched' {
        Expand-HomePath -Path 'C:\plain\path' | Should -Be 'C:\plain\path'
    }

    It 'leaves unsupported ~user forms untouched' {
        Expand-HomePath -Path '~user/tools' | Should -Be '~user/tools'
    }
}

Describe 'Get-XdgConfigPath' {
    It 'uses the LocalAppData scope by default' {
        Get-XdgConfigPath -Name 'some-new-tool' | Should -Be (Join-Path $env:LOCALAPPDATA 'some-new-tool')
        Get-XdgConfigPath -Name 'nvim' | Should -Be (Join-Path $env:LOCALAPPDATA 'nvim')
    }

    It 'routes Roaming entries to AppData' {
        Get-XdgConfigPath -Name 'alacritty' | Should -Be (Join-Path $env:APPDATA 'alacritty')
        Get-XdgConfigPath -Name 'opencode' | Should -Be (Join-Path $env:APPDATA 'opencode')
    }
}

Describe 'Link-DotfilesXdgConfigDirs' {
    # pip is skipped by the XDG whole-dir linking (its Windows config file is
    # pip.ini, not pip.conf), so a link left by an earlier run must be removed
    # instead of being written through into the clone (issue #38).
    It 'removes a stale whole-dir link for the skipped pip dir, then links pip.ini by name' {
        $pipDir = Join-Path $script:Clone 'config/pip'
        New-Item -ItemType Directory -Force -Path $pipDir | Out-Null
        Set-Content -LiteralPath (Join-Path $pipDir 'pip.conf') -Value 'uploaded-prior-to = P7D'

        $appDataPip = Join-Path $env:APPDATA 'pip'
        New-Item -ItemType SymbolicLink -Path $appDataPip -Target $pipDir -Force | Out-Null

        Link-DotfilesXdgConfigDirs

        (Test-Path -LiteralPath $appDataPip) | Should -BeFalse
        (Get-Item -LiteralPath $pipDir -Force).LinkType | Should -BeNullOrEmpty

        # The manifest then links pip.ini under its Windows name.
        Link-DotfileFile -RelSrc 'config/pip/pip.conf' -Dest (Join-Path $appDataPip 'pip.ini')
        Get-Content -LiteralPath (Join-Path $appDataPip 'pip.ini') | Should -Be 'uploaded-prior-to = P7D'
        Remove-Item -LiteralPath $appDataPip -Recurse -Force
    }

    It 'links non-skipped dirs as whole-dir links' {
        $target = Join-Path $env:LOCALAPPDATA 'nvim'
        if ((Test-Path -LiteralPath $target) -and -not ((Get-Item -LiteralPath $target).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
        Link-DotfilesXdgConfigDirs
        $linked = Get-Item -LiteralPath $target
        ($linked.Attributes -band [IO.FileAttributes]::ReparsePoint) | Should -Not -Be 0
    }

    It 'leaves a real (non-link) skipped dir untouched' {
        $appDataPip = Join-Path $env:APPDATA 'pip'
        New-Item -ItemType Directory -Force -Path $appDataPip | Out-Null
        Set-Content -LiteralPath (Join-Path $appDataPip 'pip.conf') -Value 'pre-existing'

        Link-DotfilesXdgConfigDirs

        (Get-Content -LiteralPath (Join-Path $appDataPip 'pip.conf')) | Should -Be 'pre-existing'
        Remove-Item -LiteralPath $appDataPip -Recurse -Force
    }
}

Describe 'Copy-DotfileFile' {
    It 'copies a clone file to a missing destination' {
        $dest = Join-Path $script:Sandbox 'out/init.lua'
        Copy-DotfileFile -RelSrc 'config/nvim/init.lua' -Dest $dest
        Get-Content -LiteralPath $dest | Should -Be '-- test'
    }

    It 'does not overwrite an existing destination' {
        $dest = Join-Path $script:Sandbox 'out/exists.lua'
        Set-Content -LiteralPath $dest -Value 'original'
        Copy-DotfileFile -RelSrc 'config/nvim/init.lua' -Dest $dest
        Get-Content -LiteralPath $dest | Should -Be 'original'
    }

    It 'does nothing when the clone source is missing' {
        $dest = Join-Path $script:Sandbox 'out/missing.lua'
        Copy-DotfileFile -RelSrc 'config/nvim/nope.lua' -Dest $dest
        Test-Path -LiteralPath $dest | Should -BeFalse
    }
}

Describe 'Link-DotfileFile' {
    It 'creates a symlink to the clone source' {
        $dest = Join-Path $script:Sandbox 'home/vimrc-link'
        Link-DotfileFile -RelSrc 'config/nvim/init.lua' -Dest $dest
        (Get-Item -LiteralPath $dest -Force).LinkTarget | Should -Be (Join-Path $script:Clone 'config/nvim/init.lua')
    }

    It 'backs up an existing real destination before linking' {
        $dest = Join-Path $script:Sandbox 'home/real-dest'
        Set-Content -LiteralPath $dest -Value 'real content'
        Link-DotfileFile -RelSrc 'config/nvim/init.lua' -Dest $dest
        (Get-Item -LiteralPath $dest -Force).LinkTarget | Should -Be (Join-Path $script:Clone 'config/nvim/init.lua')
        $backup = Get-ChildItem -LiteralPath (Split-Path -Parent $dest) -Filter 'real-dest.dotfiles-bak-*' -Force
        $backup | Should -HaveCount 1
        Get-Content -LiteralPath $backup[0].FullName | Should -Be 'real content'
    }

    It 'leaves an already-correct link untouched' {
        $dest = Join-Path $script:Sandbox 'home/correct-dest'
        Link-DotfileFile -RelSrc 'config/nvim/init.lua' -Dest $dest
        $before = (Get-Item -LiteralPath $dest -Force).LinkTarget
        Link-DotfileFile -RelSrc 'config/nvim/init.lua' -Dest $dest
        (Get-Item -LiteralPath $dest -Force).LinkTarget | Should -Be $before
        (Get-ChildItem -LiteralPath (Split-Path -Parent $dest) -Filter 'correct-dest.dotfiles-bak-*' -Force | Measure-Object).Count | Should -Be 0
    }

    It 'relinks a link that points somewhere else' {
        $dest = Join-Path $script:Sandbox 'home/wrong-dest'
        $elsewhere = Join-Path $script:Sandbox 'elsewhere.lua'
        Set-Content -LiteralPath $elsewhere -Value 'other'
        New-Item -ItemType SymbolicLink -Path $dest -Target $elsewhere | Out-Null
        Link-DotfileFile -RelSrc 'config/nvim/init.lua' -Dest $dest
        (Get-Item -LiteralPath $dest -Force).LinkTarget | Should -Be (Join-Path $script:Clone 'config/nvim/init.lua')
    }
}

Describe 'Install-DotfilesFromManifest' {
    It 'handles file and link entries and skips comments, blanks, and short lines' {
        $destHome = Join-Path $script:Sandbox 'mhome'
        New-Item -ItemType Directory -Force -Path $destHome | Out-Null
        Set-Content -LiteralPath (Join-Path $script:Clone 'source.txt') -Value 'manifest content'

        $manifest = Join-Path $script:Sandbox 'dotfiles.manifest'
        @(
            '# a comment line',
            '',
            '   ',
            'short-line only-two-fields',
            "file config/nvim/init.lua $destHome/copied-init.lua",
            "link config/nvim/init.lua $destHome/linked-init.lua",
            "file source.txt $destHome/source-copy.txt"
        ) | Set-Content -LiteralPath $manifest

        Install-DotfilesFromManifest -Manifest $manifest

        Get-Content -LiteralPath (Join-Path $destHome 'copied-init.lua') | Should -Be '-- test'
        (Get-Item -LiteralPath (Join-Path $destHome 'linked-init.lua') -Force).LinkTarget | Should -Be (Join-Path $script:Clone 'config/nvim/init.lua')
        Get-Content -LiteralPath (Join-Path $destHome 'source-copy.txt') | Should -Be 'manifest content'
        Test-Path -LiteralPath (Join-Path $destHome 'only-two-fields') | Should -BeFalse
    }
}
